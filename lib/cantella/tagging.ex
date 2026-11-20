defmodule Cantella.Tagging do
  @moduledoc """
  Editing embedded tags album-first (ADR-0009). An Editor edits a Release;
  `plan/3` works out, per Audio File and Copy, which fields change and what
  to tell the tag writer through each format's `Profile`; an approved plan
  becomes a Tag Change, written by `TagWriteWorker`.

  Every file is written through the spec's cycle (§6) in `Tagging.Writer`:
  check it hasn't changed since it was last read, make sure a Tag Snapshot
  of it exists, write a hidden copy, read the copy back and verify it, check
  the Audio Payload is untouched, then swap it in atomically and record the
  new Tag Snapshot. A file that fails is left exactly as it was.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release
  alias Cantella.Library.FileType

  alias Cantella.Tagging.{
    Fields,
    History,
    Pending,
    Profile,
    TagChange,
    TagChangeFile,
    TagWriteWorker,
    Unwritten,
    Writer
  }

  defdelegate release_fields(), to: Fields
  defdelegate track_fields(), to: Fields
  defdelegate id_fields(), to: Fields
  defdelegate fields(), to: Fields
  defdelegate label(field), to: Fields
  defdelegate file_values(file), to: Fields
  defdelegate tag_values(file), to: Fields
  defdelegate shown(field, value), to: Fields
  defdelegate same_value?(a, b), to: Fields

  defdelegate unwritten(opts), to: Unwritten
  defdelegate attention(), to: Unwritten
  defdelegate write_unwritten(scope, ids), to: Unwritten
  defdelegate discard(scope, ids), to: Unwritten

  defdelegate list_changes(scope), to: History
  defdelegate list_changes(scope, opts), to: History
  defdelegate get_change!(id), to: History
  defdelegate latest_change(release_id), to: History
  defdelegate subscribe(release_id), to: History
  defdelegate broadcast_change(change), to: History
  defdelegate subscribe_artist(artist_id), to: History

  @doc """
  What the editor shows for a Release: each field's value from the best
  Copy, with every distinct value and the files holding it (more than one
  means Mixed); the same per Track; and the tags Cantella doesn't edit.
  """
  def editor(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, release} <- Catalogue.get_release(scope, release_id) do
      files = present_files(release)

      tracks =
        Enum.map(release.tracks, fn track ->
          %{track: track, values: field_values(present(track.audio_files), Fields.track_fields())}
        end)

      {:ok,
       %{
         release: release,
         values: field_values(files, Fields.release_fields() ++ Fields.id_fields()),
         tracks: tracks,
         other_tags: other_tags(files)
       }}
    end
  end

  @doc """
  A Release's field values as its files hold them: `field => %{value,
  variants}`, with more than one variant meaning the files differ. The
  Release must have its Tracks and their Audio Files loaded.
  """
  def release_values(%Release{} = release),
    do: field_values(present_files(release), Fields.release_fields() ++ Fields.id_fields())

  # field => %{value: best Copy's value, variants: [{value, [files]}]}
  defp field_values(files, fields) do
    best = best_first(files)

    Map.new(fields, fn field ->
      variants =
        best
        |> Enum.group_by(&shown(field, file_values(&1)[field]))
        |> Enum.map(fn {_shown, files} -> {file_values(hd(files))[field], files} end)
        |> Enum.sort_by(fn {_value, files} -> Enum.find_index(best, &(&1 == hd(files))) end)

      value = if best == [], do: nil, else: file_values(hd(best))[field]
      {field, %{value: value, variants: variants}}
    end)
  end

  defp other_tags(files) do
    files
    |> Enum.flat_map(fn file ->
      tag_format = Profile.tag_format(file.format)

      for {key, values} <- file.tags || %{}, not Profile.editable_key?(tag_format, key) do
        {key, Enum.join(values, "; "), file}
      end
    end)
    |> Enum.group_by(fn {key, _value, _file} -> String.upcase(key) end)
    |> Enum.map(fn {_upper, entries} ->
      {key, _, _} = hd(entries)

      values =
        entries
        |> Enum.group_by(&elem(&1, 1), &elem(&1, 2))
        |> Enum.map(fn {value, files} -> %{value: value, files: length(files)} end)
        |> Enum.sort_by(&(-&1.files))

      %{key: key, values: values}
    end)
    |> Enum.sort_by(&String.downcase(&1.key))
  end

  ## Planning

  @doc """
  What saving `edits` would do to each of the Release's files. Locked
  fields are left out, unless `ignore_locks: true` (putting one back).

  `edits` is `%{release: %{field => value}, tracks: %{track_id => %{field
  => value}}}` holding only the fields the Editor changed; `track` and
  `disc` take a number (or nil). Totals are worked out from the Release.
  Returns `%{files: [entry], unwritable: [entry], unchanged: count,
  notices: [text], edited: [field]}`, where an entry is `%{file, tag_format, fields:
  %{field => {old, new}}, changes, instructions}` (unwritable entries add
  a `reason`).
  """
  def plan(%Scope{} = scope, %Release{} = release, edits, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      # Locked fields stay as they are (#150), unless putting one back.
      edits =
        if opts[:ignore_locks],
          do: edits,
          else:
            Cantella.Tagging.Locks.drop_locked(
              edits,
              Cantella.Tagging.Locks.for_release(release.id)
            )

      numbering = numbering(release, edits)

      entries =
        for track <- release.tracks,
            file <- present(track.audio_files),
            entry = entry(file, track, edits, numbering),
            entry != nil,
            do: entry

      %{files: writable, unwritable: unwritable} = split_writable(entries)

      unchanged = length(present_files(release)) - length(entries)

      edited =
        Map.keys(edits.release) ++
          Enum.flat_map(edits.tracks, fn {_id, edits} -> Map.keys(edits) end)

      {:ok,
       %{
         files: writable,
         unwritable: unwritable,
         unchanged: unchanged,
         notices: notices(writable),
         edited: Enum.uniq(edited)
       }}
    end
  end

  defp entry(file, track, edits, numbering) do
    current = file_values(file)
    track_edits = Map.get(edits.tracks, track.id, %{})

    wanted =
      current
      |> Map.merge(edits.release)
      |> Map.merge(Map.drop(track_edits, [:track, :disc]))

    changed =
      for field <-
            Fields.release_fields() ++
              [:title, :artist] ++
              Fields.id_fields() ++
              Fields.track_id_fields(),
          not same_value?(wanted[field], current[field]),
          into: %{},
          do: {field, wanted[field]}

    %{track: n, disc: disc, track_total: track_total, disc_total: disc_total} =
      numbering[track.id]

    renumbered? = n != elem(current.track, 0) or disc != elem(current.disc, 0)

    # A total the file has is kept; a missing one is only filled when the
    # Release is clearly complete, so holding part of an album never
    # rewrites "of 27" as "of 1".
    track_no = if n, do: {n, elem(current.track, 1) || track_total}, else: {nil, nil}
    disc_no = {disc, elem(current.disc, 1) || disc_total}

    # Totals are only written to files that are written anyway.
    changed =
      if changed != %{} or renumbered? do
        changed
        |> put_if_different(:track, track_no, current.track)
        |> put_if_different(:disc, disc_no, current.disc)
      else
        changed
      end

    if changed != %{}, do: build_entry(file, current, changed)
  end

  @doc false
  # What setting `changed` (field => value) means for one file, given its
  # current values.
  def build_entry(file, current, changed) do
    tag_format = Profile.tag_format(file.format)

    %{
      file: file,
      tag_format: tag_format,
      changes: changed,
      fields: Map.new(changed, fn {field, new} -> {field, {current[field], new}} end),
      instructions: Profile.instructions(tag_format, changed, file.tags)
    }
  end

  @doc false
  # Which entries can be written now, which can't and why, and the notices.
  def split_writable(entries) do
    writable_roots = entries |> Enum.map(& &1.file) |> Unwritten.writable_roots()

    {unwritable, writable} =
      entries
      |> Enum.map(&Map.put(&1, :reason, Unwritten.unwritable_reason(&1.file, writable_roots)))
      |> Enum.split_with(& &1.reason)

    %{files: writable, unwritable: unwritable, notices: notices(writable)}
  end

  defp put_if_different(changed, field, wanted, current),
    do: if(wanted == current, do: changed, else: Map.put(changed, field, wanted))

  # Each Track's track and disc number after the edits, with the totals
  # to fill in where a file has none: only for a disc numbered 1..n with
  # nothing missing, and only when the discs are numbered 1..n too.
  defp numbering(release, edits) do
    numbers =
      Map.new(release.tracks, fn track ->
        track_edits = Map.get(edits.tracks, track.id, %{})

        {track.id,
         {Map.get(track_edits, :track, track.track_number),
          Map.get(track_edits, :disc, track.disc_number) || 1}}
      end)

    by_disc = numbers |> Map.values() |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
    complete = fn ns -> Enum.sort(ns) == Enum.to_list(1..length(ns)//1) end

    track_totals =
      Map.new(by_disc, fn {disc, ns} -> {disc, if(complete.(ns), do: length(ns))} end)

    discs = Map.keys(by_disc)
    disc_total = if complete.(discs), do: length(discs)

    Map.new(numbers, fn {id, {n, disc}} ->
      {id, %{track: n, disc: disc, track_total: track_totals[disc], disc_total: disc_total}}
    end)
  end

  defp notices(entries) do
    upgrades =
      Enum.count(entries, fn %{file: file} ->
        file.format == :mp3 and is_binary(file.tag_format) and
          String.starts_with?(file.tag_format, "ID3v2.") and file.tag_format != "ID3v2.4"
      end)

    upgrade =
      if upgrades > 0,
        do: [
          "#{upgrades} MP3 #{if upgrades == 1, do: "file is", else: "files are"} upgraded to ID3v2.4"
        ],
        else: []

    upgrade ++ (entries |> Enum.flat_map(& &1.instructions.notices) |> Enum.uniq())
  end

  ## Approving and writing

  @doc """
  Records an approved Release edit as a Tag Change and queues writing it.
  `details` may note where accepted values came from: `%{"accepted" =>
  %{field => [source]}}`.
  """
  def create_change(%Scope{} = scope, %Release{} = release, plan, opts \\ []) do
    fields = Enum.sort_by(plan.edited, fn f -> Enum.find_index(fields(), &(&1 == f)) end)

    record_change(scope, plan,
      kind: :release_edit,
      summary: "#{release.title}: #{Enum.map_join(fields, ", ", &label/1)}",
      release_id: release.id,
      label: release.title,
      details: Keyword.get(opts, :details, %{})
    )
  end

  @doc false
  # Records an approved plan as a Tag Change of `kind`, discards the waiting
  # edits it lists (`plan.discard`), and queues writing the rest.
  def record_change(%Scope{} = scope, plan, opts) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok, change} =
        Repo.transact(fn ->
          change =
            Repo.insert!(%TagChange{
              kind: Keyword.fetch!(opts, :kind),
              summary: Keyword.fetch!(opts, :summary),
              release_id: opts[:release_id],
              artist_id: opts[:artist_id],
              details: Keyword.get(opts, :details, %{}),
              user_id: scope.user.id
            })

          for entry <- plan.files, do: insert_file!(change, entry, :pending, nil)
          for entry <- plan.unwritable, do: insert_file!(change, entry, :unwritten, entry.reason)

          Repo.update_all(
            from(f in TagChangeFile, where: f.id in ^Map.get(plan, :discard, [])),
            set: [status: :discarded, updated_at: DateTime.utc_now()]
          )

          {:ok, _job} =
            %{tag_change_id: change.id}
            |> TagWriteWorker.new(meta: %{label: "Write tags · #{Keyword.fetch!(opts, :label)}"})
            |> Oban.insert()

          {:ok, change}
        end)

      Cantella.Activity.broadcast_change()
      History.broadcast(change)
      {:ok, change}
    end
  end

  defp insert_file!(change, entry, status, error) do
    Repo.insert!(%TagChangeFile{
      tag_change_id: change.id,
      audio_file_id: entry.file.id,
      tag_format: entry.tag_format,
      fields:
        Map.new(entry.fields, fn {field, {old, new}} ->
          {field, %{"old" => shown(field, old), "new" => shown(field, new)}}
        end),
      instructions:
        Map.merge(
          %{"set" => entry.instructions.set, "delete" => entry.instructions.delete},
          Map.take(entry.instructions, [:pictures, :pictures_before])
          |> Map.new(fn {key, value} -> {to_string(key), value} end)
        ),
      changes: Pending.encode(entry.changes),
      # The front cover is shown, but put back by its pictures, not as a field.
      # Tags named as the file names them (a Copy update) are only shown:
      # those are put back from the Tag Snapshot.
      previous:
        if(entry[:raw_tags],
          do: %{},
          else:
            Pending.encode(
              for {field, {old, _new}} <- entry.fields,
                  field != :front_cover,
                  into: %{},
                  do: {field, old}
            )
        ),
      restore_snapshot_id: entry[:restore] && entry.restore.id,
      status: status,
      error: error
    })
  end

  @doc "Writes a Tag Change's pending files, then catalogues its Release again."
  def perform_change(id) do
    case Repo.get(TagChange, id) do
      nil ->
        :ok

      change ->
        change = change |> Ecto.Changeset.change(status: :running) |> Repo.update!()
        History.broadcast(change)

        # An Artwork Change's folder images go first: they're kept either way.
        change = Cantella.Artwork.Folder.perform_change(change)

        Repo.all(
          from f in TagChangeFile,
            where: f.tag_change_id == ^id and f.status == :pending,
            order_by: f.inserted_at
        )
        |> Enum.each(fn change_file ->
          result =
            if change_file.restore_snapshot_id,
              do: Writer.restore_file(change_file),
              else: Writer.write_file(change_file)

          case result do
            :ok -> :ok
            {:error, message} -> fail!(change_file, message)
          end

          History.broadcast(change)
        end)

        if change.kind == :artist_edit and change.artist_id,
          do: Catalogue.rename_artist!(change.artist_id, change.details["name"])

        Enum.each(Unwritten.affected_releases(change), &Catalogue.recatalogue_release!/1)
        change = change |> Ecto.Changeset.change(status: :completed) |> Repo.update!()
        Enum.each(Unwritten.affected_releases(change), &Cantella.ReplayGain.refresh_status/1)
        History.broadcast(change)
        :ok
    end
  end

  # The edit still stands; the file just doesn't have it yet.
  defp fail!(change_file, message) do
    change_file |> Ecto.Changeset.change(status: :unwritten, error: message) |> Repo.update!()
  end

  defp present_files(release),
    do: for(track <- release.tracks, file <- present(track.audio_files), do: file)

  defp present(files), do: Enum.reject(files, & &1.missing_since)

  defp best_first(files) do
    order =
      files
      |> Enum.map(&{FileType.of(&1), &1.bitrate})
      |> FileType.sort()
      |> Enum.with_index()
      |> Map.new()

    Enum.sort_by(files, &order[FileType.of(&1)])
  end
end
