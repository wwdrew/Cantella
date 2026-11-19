defmodule Cantella.Tagging do
  @moduledoc """
  Editing embedded tags album-first (ADR-0009). An Editor edits a Release;
  `plan/3` works out, per Audio File and Copy, which fields change and what
  to tell the tag writer through each format's `Profile`; an approved plan
  becomes a Tag Change, written by `TagWriteWorker`.

  Every file is written through the spec's cycle (§6): check it hasn't
  changed since it was last read, make sure a Tag Snapshot of it exists,
  write a hidden copy, read the copy back and verify it, check the Audio
  Payload is untouched, then swap it in atomically and record the new Tag
  Snapshot. A file that fails is left exactly as it was.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, Library, Repo, TagSnapshots}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Release, TagFields}
  alias Cantella.Library.{AudioFile, FileHistory, FileType}
  alias Cantella.Media.Mutagen
  alias Cantella.Tagging.{Pending, Profile, TagChange, TagChangeFile, TagWriteWorker}

  @pubsub Cantella.PubSub

  @release_fields [:album, :album_artist, :date, :original_date, :genre, :compilation] ++
                    TagFields.edition_fields()
  @track_fields [:title, :artist, :track, :disc]
  # The release-level MusicBrainz IDs: not edited by hand, but a move
  # brings them into line with the Release the files join.
  @id_fields [
    :release_mbid,
    :release_group_mbid,
    :album_artist_mbid,
    :discogs_release_id,
    :discogs_master_id
  ]
  # A Track's own IDs: never edited by hand, only accepted as Suggested values.
  @track_id_fields [:recording_mbid, :acoustid_id]
  def release_fields, do: @release_fields
  def track_fields, do: @track_fields
  def id_fields, do: @id_fields

  @doc "Every field, in the order they're shown."
  def fields, do: @release_fields ++ @track_fields ++ @id_fields ++ @track_id_fields

  @labels %{
    album: "title",
    album_artist: "album artist",
    date: "release date",
    original_date: "original date",
    genre: "genre",
    compilation: "compilation",
    title: "track title",
    artist: "track artist",
    track: "track number",
    disc: "disc number",
    release_mbid: "MusicBrainz album ID",
    release_group_mbid: "MusicBrainz release group ID",
    album_artist_mbid: "MusicBrainz album artist ID",
    discogs_release_id: "Discogs release ID",
    discogs_master_id: "Discogs Master ID",
    recording_mbid: "MusicBrainz recording ID",
    acoustid_id: "AcoustID ID",
    label: "label",
    catalog_number: "catalogue number",
    barcode: "barcode",
    media: "media",
    country: "country",
    front_cover: "front cover"
  }
  def label(field) when is_atom(field), do: Map.fetch!(@labels, field)

  # As stored: a field's name, or a tag key as the file names it (a Copy
  # update), shown as it is.
  def label(field) when is_binary(field) do
    case Enum.find(Map.keys(@labels), &(Atom.to_string(&1) == field)) do
      nil -> field
      atom -> label(atom)
    end
  end

  ## Reading

  @doc """
  The editable field values of an Audio File: its tags, with any Tag
  Changes it doesn't have yet applied.
  """
  def file_values(%AudioFile{tags: tags} = file),
    do:
      (tags || %{})
      |> TagFields.extract()
      |> TagFields.apply_edits(Pending.edits(file.id))
      |> values()

  @doc "The editable field values in an Audio File's tags alone, as they are on disk."
  def tag_values(%AudioFile{tags: tags}), do: (tags || %{}) |> TagFields.extract() |> values()

  defp values(f) do
    %{
      album: f.album,
      album_artist: f.album_artist,
      date: f.date,
      original_date: f.original_date,
      genre: f.genre,
      compilation: f.compilation,
      title: f.title,
      artist: f.artist,
      track: {f.track_number, f.track_total},
      disc: {f.disc_number, f.disc_total},
      release_mbid: f.release_mbid,
      release_group_mbid: f.release_group_mbid,
      album_artist_mbid: f.album_artist_mbid,
      discogs_release_id: f.discogs_release_id,
      discogs_master_id: f.discogs_master_id,
      recording_mbid: f.recording_mbid,
      acoustid_id: f.acoustid_id
    }
    |> Map.merge(Map.take(f, TagFields.edition_fields()))
  end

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
          %{track: track, values: field_values(present(track.audio_files), @track_fields)}
        end)

      {:ok,
       %{
         release: release,
         values: field_values(files, @release_fields ++ @id_fields),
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
    do: field_values(present_files(release), @release_fields ++ @id_fields)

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
      for field <- @release_fields ++ [:title, :artist] ++ @id_fields ++ @track_id_fields,
          normal(wanted[field]) != normal(current[field]),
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
    writable_roots = entries |> Enum.map(& &1.file) |> writable_roots()

    {unwritable, writable} =
      entries
      |> Enum.map(&Map.put(&1, :reason, unwritable_reason(&1.file, writable_roots)))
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

  defp unwritable_reason(file, writable_roots) do
    cond do
      file.missing_since -> "Missing"
      is_nil(file.audio_hash) -> "No Tag Snapshot"
      not MapSet.member?(writable_roots, file.storage_root_id) -> "Its Storage Root is read-only"
      true -> nil
    end
  end

  defp writable_roots(files) do
    files
    |> Enum.map(& &1.storage_root_id)
    |> Enum.uniq()
    |> Enum.filter(fn id ->
      root = Library.get_storage_root(id)
      root && Library.check_storage_root(root).status == :ok
    end)
    |> MapSet.new()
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
      broadcast(change)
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
        broadcast(change)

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
              do: restore_file(change_file),
              else: write_file(change_file)

          case result do
            :ok -> :ok
            {:error, message} -> fail!(change_file, message)
          end

          broadcast(change)
        end)

        if change.kind == :artist_edit and change.artist_id,
          do: Catalogue.rename_artist!(change.artist_id, change.details["name"])

        Enum.each(affected_releases(change), &Catalogue.recatalogue_release!/1)
        change = change |> Ecto.Changeset.change(status: :completed) |> Repo.update!()
        Enum.each(affected_releases(change), &Cantella.ReplayGain.refresh_status/1)
        broadcast(change)
        :ok
    end
  end

  # The edit still stands; the file just doesn't have it yet.
  defp fail!(change_file, message) do
    change_file |> Ecto.Changeset.change(status: :unwritten, error: message) |> Repo.update!()
  end

  defp write_file(%TagChangeFile{} = change_file) do
    file = AudioFile |> Repo.get!(change_file.audio_file_id) |> Repo.preload(:storage_root)
    path = Path.join(file.storage_root.path, file.relative_path)

    tmp =
      Path.join(
        Path.dirname(path),
        ".#{Path.basename(path)}.#{System.unique_integer([:positive])}.writing"
      )

    %{"set" => set, "delete" => delete} = change_file.instructions
    pictures = change_file.instructions["pictures"]

    try do
      with :ok <- if(file.missing_since, do: {:error, "Missing"}, else: :ok),
           {:ok, before} <- TagSnapshots.capture(path, file.format),
           :ok <- unchanged_since_read(before, file),
           {:ok, before_snapshot} <- TagSnapshots.ensure(file, before),
           {:ok, %{mode: mode}} <- stat(path),
           :ok <- file_op(File.cp(path, tmp), "Couldn't copy it to write"),
           :ok <- file_op(File.chmod(tmp, mode), "Couldn't copy it to write"),
           :ok <-
             Mutagen.write(Mutagen, tmp, change_file.tag_format, set, delete, files_for(pictures)),
           {:ok, read} <- Mutagen.read(tmp),
           :ok <- verify(read.tags, set, delete),
           :ok <- verify_pictures(read.pictures, pictures),
           {:ok, written} <- TagSnapshots.capture(tmp, file.format),
           :ok <- same_audio(written, before),
           :ok <- file_op(File.rename(tmp, path), "Couldn't replace the file") do
        record_written!(file, change_file, path, read, written, before_snapshot)
      end
    after
      File.rm(tmp)
    end
  end

  # Puts a file back to a Tag Snapshot, byte for byte (TagSnapshots.restore
  # writes beside it, checks the result and swaps it in).
  defp restore_file(%TagChangeFile{} = change_file) do
    file = AudioFile |> Repo.get!(change_file.audio_file_id) |> Repo.preload(:storage_root)
    path = Path.join(file.storage_root.path, file.relative_path)
    snapshot = Repo.get!(TagSnapshots.TagSnapshot, change_file.restore_snapshot_id)

    with :ok <- if(file.missing_since, do: {:error, "Missing"}, else: :ok),
         {:ok, before} <- TagSnapshots.capture(path, file.format),
         :ok <- unchanged_since_read(before, file),
         {:ok, before_snapshot} <- TagSnapshots.ensure(file, before),
         :ok <- restore(snapshot, path),
         {:ok, read} <- Mutagen.read(path),
         {:ok, restored} <- TagSnapshots.capture(path, file.format) do
      record_written!(file, change_file, path, read, restored, before_snapshot)
    end
  end

  defp restore(snapshot, path) do
    case TagSnapshots.restore(snapshot, path, path) do
      :ok ->
        :ok

      {:error, :audio_changed} ->
        {:error, "Its audio changed since then, so its old tags can't be restored"}

      {:error, message} ->
        {:error, message}
    end
  end

  # The Releases a change's files belong to, which need cataloguing again.
  defp affected_releases(change) do
    from_files =
      Repo.all(
        from f in TagChangeFile,
          join: a in AudioFile,
          on: a.id == f.audio_file_id,
          join: t in Cantella.Catalogue.Track,
          on: t.id == a.track_id,
          where: f.tag_change_id == ^change.id,
          distinct: true,
          select: t.release_id
      )

    Enum.uniq(List.wrap(change.release_id) ++ from_files)
  end

  defp unchanged_since_read(capture, file) do
    if capture.file_hash == file.file_hash,
      do: :ok,
      else: {:error, "Changed on disk since it was last read. Scan it first."}
  end

  defp same_audio(written, before) do
    if written.audio_hash == before.audio_hash,
      do: :ok,
      else: {:error, "Writing would have changed the audio"}
  end

  defp stat(path), do: path |> File.stat(time: :posix) |> file_op("Can't be read")

  defp file_op(:ok, _message), do: :ok
  defp file_op({:ok, _} = ok, _message), do: ok
  defp file_op({:error, reason}, message), do: {:error, "#{message} (#{reason})"}

  # Every key set reads back with exactly those values; every key deleted is gone.
  defp verify(tags, set, delete) do
    read = Map.new(tags, fn {key, values} -> {String.downcase(key), values} end)

    mismatch =
      Enum.find(set, fn {key, values} -> read[String.downcase(key)] != expected(key, values) end)

    leftover =
      Enum.find(delete, &(Map.has_key?(read, String.downcase(&1)) and not Map.has_key?(set, &1)))

    cond do
      mismatch -> {:error, "Didn't read back as written (#{elem(mismatch, 0)})"}
      leftover -> {:error, "Didn't read back as written (#{leftover} still there)"}
      true -> :ok
    end
  end

  # Pictures to write, each read from the image Cantella kept.
  defp files_for(nil), do: nil

  defp files_for(pictures) do
    for p <- pictures do
      %{
        "type" => p["type"],
        "mime" => p["mime"],
        "description" => p["description"],
        "file" => Cantella.Artwork.Store.path(p["sha256"])
      }
    end
  end

  # The pictures read back are the ones written, in order, by type and size.
  defp verify_pictures(_read, nil), do: :ok

  defp verify_pictures(read, wanted) do
    got = Enum.map(read, &{&1["type"], &1["size"]})

    expected =
      for p <- wanted do
        {:ok, %{size: size}} = File.stat(Cantella.Artwork.Store.path(p["sha256"]))
        {Cantella.Artwork.Pictures.type_name(p["type"]), size}
      end

    # MP4 covers have no types: each reads back as a front cover.
    if got == expected or Enum.map(got, &elem(&1, 1)) == Enum.map(expected, &elem(&1, 1)),
      do: :ok,
      else: {:error, "Didn't read back as written (pictures)"}
  end

  # How the tag reader reports what was written (MP4 track and disc pairs
  # as "3/9", or "3" with no total).
  defp expected(key, [n, total]) when key in ["trkn", "disk"],
    do: [if(total in [0, nil], do: "#{n}", else: "#{n}/#{total}")]

  defp expected(_key, values), do: Enum.map(values, &to_string/1)

  defp record_written!(file, change_file, path, read, written, before_snapshot) do
    {:ok, %{size: size, mtime: mtime}} = File.stat(path, time: :posix)

    {:ok, _} =
      Repo.transact(fn ->
        {:ok, snapshot} = TagSnapshots.record(file, :tags_changed, written)

        file =
          file
          |> Ecto.Changeset.change(
            file_hash: written.file_hash,
            size: size,
            mtime: DateTime.from_unix!(mtime),
            tags: read.tags,
            pictures: read.pictures,
            tag_format: read.tag_format,
            catalogued_at: nil
          )
          |> Repo.update!()

        FileHistory.add_version!(file, :tags_written,
          snapshot: snapshot,
          details: %{"tag_change_id" => change_file.tag_change_id}
        )

        change_file
        |> Ecto.Changeset.change(
          status: :written,
          error: nil,
          before_snapshot_id: before_snapshot.id,
          after_snapshot_id: snapshot.id
        )
        |> Repo.update!()

        {:ok, file}
      end)

    :ok
  end

  ## Unwritten Tag Changes

  @doc """
  The Unwritten Tag Changes (and conflicts) for a Release or an Audio File,
  oldest first, each with its file and whether it could be written now.
  Never written without an Editor asking (ADR-0009).
  """
  def unwritten(release_id: release_id) do
    on_release =
      from a in AudioFile,
        join: t in Catalogue.Track,
        on: t.id == a.track_id,
        where: t.release_id == ^release_id,
        select: a.id

    unwritten_where(
      dynamic([f, c], c.release_id == ^release_id or f.audio_file_id in subquery(on_release))
    )
  end

  def unwritten(audio_file_id: file_id),
    do: unwritten_where(dynamic([f], f.audio_file_id == ^file_id))

  def unwritten(tag_change_id: change_id),
    do: unwritten_where(dynamic([f], f.tag_change_id == ^change_id))

  defp unwritten_where(condition) do
    change_files =
      Repo.all(
        from f in TagChangeFile,
          join: c in assoc(f, :tag_change),
          where: f.status in [:unwritten, :conflict],
          where: ^condition,
          order_by: f.inserted_at,
          preload: [:tag_change, audio_file: :storage_root]
      )

    writable = change_files |> Enum.map(& &1.audio_file) |> writable_roots()
    Enum.map(change_files, &%{change_file: &1, ready?: ready?(&1, writable)})
  end

  defp ready?(%TagChangeFile{status: :conflict}, _writable), do: false

  defp ready?(%TagChangeFile{audio_file: file}, writable),
    do: is_nil(unwritable_reason(file, writable))

  @doc """
  Counts for Needs attention: Unwritten Tag Changes that can't be written
  yet, ones that could be written now, and conflicts; each with a few of
  their Audio Files.
  """
  def attention do
    all =
      Repo.all(
        from f in TagChangeFile,
          where: f.status in [:unwritten, :conflict],
          preload: [audio_file: :storage_root]
      )

    writable = all |> Enum.map(& &1.audio_file) |> writable_roots()

    groups =
      Enum.group_by(all, fn
        %{status: :conflict} -> :conflicts
        change_file -> if ready?(change_file, writable), do: :ready, else: :unwritten
      end)

    Map.new([:unwritten, :ready, :conflicts], fn key ->
      files = groups |> Map.get(key, []) |> Enum.map(& &1.audio_file) |> Enum.uniq_by(& &1.id)
      {key, %{count: length(files), examples: Enum.take(files, 3)}}
    end)
  end

  @doc """
  Writes the given Unwritten Tag Changes (or conflicts, keeping the edit)
  now, as an Editor asked. Files that still can't take them stay unwritten.
  """
  def write_unwritten(%Scope{} = scope, change_file_ids) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {_, rows} =
        Repo.update_all(
          from(f in TagChangeFile,
            where: f.id in ^change_file_ids and f.status in [:unwritten, :conflict],
            select: f.tag_change_id
          ),
          set: [status: :pending, error: nil, updated_at: DateTime.utc_now()]
        )

      for change_id <- Enum.uniq(rows) do
        change = Repo.get!(TagChange, change_id) |> Repo.preload(:release)
        title = (change.release && change.release.title) || change.summary

        {:ok, _job} =
          %{tag_change_id: change.id}
          |> TagWriteWorker.new(meta: %{label: "Write tags · #{title}"})
          |> Oban.insert()

        broadcast(change)
      end

      Cantella.Activity.broadcast_change()
      {:ok, length(rows)}
    end
  end

  @doc """
  Drops the given Unwritten Tag Changes: the files keep the tags they have,
  and the catalogue goes back to them.
  """
  def discard(%Scope{} = scope, change_file_ids) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {_, rows} =
        Repo.update_all(
          from(f in TagChangeFile,
            where: f.id in ^change_file_ids and f.status in [:unwritten, :conflict],
            select: f.tag_change_id
          ),
          set: [status: :discarded, updated_at: DateTime.utc_now()]
        )

      for change <- Repo.all(from c in TagChange, where: c.id in ^Enum.uniq(rows)) do
        Enum.each(affected_releases(change), &Catalogue.recatalogue_release!/1)
        broadcast(change)
      end

      {:ok, length(rows)}
    end
  end

  ## Reading changes

  @doc """
  A page of Tag Changes, newest first, with their files' statuses.
  `filter: :unwritten` keeps those with files still waiting (unwritten or
  in conflict).
  """
  def list_changes(%Scope{} = scope, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      per_page = 50
      page = max(Keyword.get(opts, :page, 1), 1)
      query = from c in TagChange, order_by: [desc: c.inserted_at]

      query =
        case opts[:filter] do
          :unwritten ->
            waiting =
              from f in TagChangeFile,
                where: f.status in [:unwritten, :conflict],
                select: f.tag_change_id

            where(query, [c], c.id in subquery(waiting))

          _ ->
            query
        end

      total = Repo.aggregate(query, :count)

      entries =
        Repo.all(
          from c in query,
            offset: ^((page - 1) * per_page),
            limit: ^per_page,
            preload: [:user, :files]
        )

      {:ok,
       %{
         entries: entries,
         page: page,
         total_pages: max(div(total + per_page - 1, per_page), 1),
         total: total
       }}
    end
  end

  @doc "A Tag Change with its files, each with its Audio File."
  def get_change!(id),
    do: TagChange |> Repo.get!(id) |> Repo.preload([:user, files: [audio_file: :storage_root]])

  @doc "The Release's most recent Tag Change (or Move into it), or nil."
  def latest_change(release_id) do
    Repo.one(
      from c in TagChange,
        where:
          c.release_id == ^release_id or
            (c.kind == :move and fragment("?->>'to' = ?", c.details, ^release_id)),
        order_by: [desc: c.inserted_at],
        limit: 1,
        preload: [:files]
    )
  end

  @doc "Subscribes to `{:tag_change, change}` for a Release's Tag Changes."
  def subscribe(release_id), do: Phoenix.PubSub.subscribe(@pubsub, topic(release_id))

  @doc false
  def broadcast_change(change), do: broadcast(change)

  defp broadcast(%TagChange{} = change) do
    if change.release_id,
      do: Phoenix.PubSub.broadcast(@pubsub, topic(change.release_id), {:tag_change, change})

    # A Move also shows on the Release it moved tracks to.
    if change.kind == :move and change.details["to"],
      do: Phoenix.PubSub.broadcast(@pubsub, topic(change.details["to"]), {:tag_change, change})

    if change.artist_id,
      do: Phoenix.PubSub.broadcast(@pubsub, artist_topic(change.artist_id), {:tag_change, change})

    :ok
  end

  @doc "Subscribes to `{:tag_change, change}` for Tag Changes made on an Artist."
  def subscribe_artist(artist_id), do: Phoenix.PubSub.subscribe(@pubsub, artist_topic(artist_id))

  defp artist_topic(artist_id), do: "tag_changes:artist:#{artist_id}"

  defp topic(release_id), do: "tag_changes:#{release_id}"

  ## Values

  @doc "A field value as shown to people."
  def shown(_field, nil), do: nil
  def shown(:genre, []), do: nil
  def shown(:genre, genres), do: Enum.join(genres, ", ")
  def shown(:compilation, true), do: "Yes"
  def shown(:compilation, false), do: "No"
  def shown(field, {nil, _}) when field in [:track, :disc], do: nil
  def shown(field, {n, nil}) when field in [:track, :disc], do: "#{n}"
  def shown(field, {n, total}) when field in [:track, :disc], do: "#{n} of #{total}"
  def shown(_field, value), do: to_string(value)

  @doc "Whether two field values are the same, ignoring blanks and spacing."
  def same_value?(a, b), do: normal(a) == normal(b)

  defp normal(value) when is_binary(value), do: String.trim(value) |> blank()

  defp normal(value) when is_list(value),
    do: value |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) |> blank()

  defp normal(value), do: value

  defp blank(value) when value in ["", []], do: nil
  defp blank(value), do: value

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
