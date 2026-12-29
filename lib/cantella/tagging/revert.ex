defmodule Cantella.Tagging.Revert do
  @moduledoc """
  Undo and Revert (ADR-0009) for an Audio File, a Release or an Artist.

    * `{:undo, change_id}` reverses one Tag Change
    * `:last` undoes the most recent Tag Change in scope
    * `{:before, change_id}` reverses that change and every later one
    * `:baseline` puts every file back to its Baseline Tag Snapshot

  The first three work field by field: a field goes back to its value
  before the reversed changes only if it still holds what they wrote, so
  later edits (in Cantella or another tool) and every other tag survive.
  Edits that never reached their file are simply discarded. `:baseline`
  restores files byte for byte. Each is planned for a preview, then
  recorded as a new Tag Change with its own undo.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo, TagSnapshots, Tagging}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Artist, Release, Track}
  alias Cantella.Library.AudioFile
  alias Cantella.Tagging.{TagChange, TagChangeFile}

  @waiting [:pending, :unwritten, :conflict]

  @doc """
  What `ref` (`{:file, id}`, `{:release, id}`, `{:artist, id}`, or
  `{:change, id}` for a Tag Change's own files) covers:
  its name, its present Audio Files and, for a Release, its id.
  """
  def subject({:file, id}) do
    file = AudioFile |> Repo.get!(id) |> Repo.preload(:storage_root)

    release_id =
      file.track_id &&
        Repo.one(from t in Track, where: t.id == ^file.track_id, select: t.release_id)

    %{name: Path.basename(file.relative_path), files: present([file]), release_id: release_id}
  end

  def subject({:change, id}) do
    change = Repo.get!(TagChange, id)

    files =
      Repo.all(
        from f in AudioFile,
          join: c in TagChangeFile,
          on: c.audio_file_id == f.id,
          where: c.tag_change_id == ^id,
          distinct: true,
          preload: :storage_root
      )

    %{name: change.summary, files: present(files), release_id: change.release_id}
  end

  def subject({:release, id}) do
    release = Repo.get!(Release, id)

    files =
      Repo.all(
        from f in AudioFile,
          join: t in Track,
          on: f.track_id == t.id,
          where: t.release_id == ^id,
          preload: :storage_root
      )

    %{name: release.title, files: present(files), release_id: id}
  end

  def subject({:artist, id}) do
    artist = Repo.get!(Artist, id)

    files =
      Repo.all(
        from f in AudioFile,
          join: t in Track,
          on: f.track_id == t.id,
          join: r in Release,
          on: t.release_id == r.id,
          where: r.artist_id == ^id or t.artist_id == ^id,
          distinct: true,
          preload: :storage_root
      )

    %{name: artist.name, files: present(files), release_id: nil}
  end

  @doc "The Tag Changes that touched `ref`'s files, newest first."
  def history(%Scope{} = scope, ref) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      ids = ref |> subject() |> Map.fetch!(:files) |> Enum.map(& &1.id)
      {:ok, changes_touching(ids)}
    end
  end

  defp changes_touching(file_ids) do
    Repo.all(
      from c in TagChange,
        where:
          c.id in subquery(
            from f in TagChangeFile, where: f.audio_file_id in ^file_ids, select: f.tag_change_id
          ),
        order_by: [desc: c.inserted_at],
        preload: [:user, files: ^from(f in TagChangeFile, where: f.audio_file_id in ^file_ids)]
    )
  end

  @doc "Plans `mode` for `ref`, to preview before `create/3`."
  def plan(%Scope{} = scope, ref, mode) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      subject = subject(ref)
      ids = Enum.map(subject.files, & &1.id)

      case mode do
        :baseline ->
          {:ok, baseline_plan(subject)}

        :last ->
          case changes_touching(ids) do
            [latest | _] -> plan(scope, ref, {:undo, latest.id})
            [] -> {:error, :nothing_to_undo}
          end

        {:undo, change_id} ->
          change = Repo.get!(TagChange, change_id)
          {:ok, reversal(subject, [change], "Undo: #{change.summary}")}

        {:before, change_id} ->
          change = Repo.get!(TagChange, change_id)

          range =
            ids
            |> changes_touching()
            |> Enum.filter(&(DateTime.compare(&1.inserted_at, change.inserted_at) != :lt))

          {:ok,
           reversal(
             subject,
             Enum.reverse(range),
             "#{subject.name}: back to before #{change.summary}"
           )}
      end
    end
  end

  @doc "Records an approved plan as a Tag Change and queues writing it."
  def create(%Scope{} = scope, ref, plan) do
    subject = subject(ref)

    Tagging.record_change(scope, plan,
      kind: plan.kind,
      summary: plan.summary,
      release_id: subject.release_id,
      label: subject.name,
      details: if(Map.get(plan, :folder, []) != [], do: %{"folder" => plan.folder}, else: %{})
    )
  end

  # Reverses `changes` (oldest first) on the subject's files.
  defp reversal(subject, changes, summary) do
    change_ids = Enum.map(changes, & &1.id)
    files_by_id = Map.new(subject.files, &{&1.id, &1})

    change_files =
      Repo.all(
        from f in TagChangeFile,
          join: c in assoc(f, :tag_change),
          where: f.tag_change_id in ^change_ids and f.audio_file_id in ^Map.keys(files_by_id),
          order_by: c.inserted_at,
          preload: [:tag_change]
      )

    {waiting, written} =
      change_files
      |> Enum.filter(&(&1.status in @waiting or &1.status == :written))
      |> Enum.split_with(&(&1.status in @waiting))

    {entries, kept} =
      written
      |> Enum.group_by(& &1.audio_file_id)
      |> Enum.reduce({[], []}, fn {file_id, cfs}, {entries, kept} ->
        file = files_by_id[file_id]
        pictures = reverse_pictures(file, cfs)
        kept = if pictures == :kept, do: [{file_id, :front_cover} | kept], else: kept

        case reverse_file(file, cfs) do
          {:restore, snapshot} ->
            {[restore_entry(file, snapshot) | entries], kept}

          {changes, kept_fields} when changes == %{} and not is_map(pictures) ->
            {entries, kept ++ kept_fields}

          {changes, kept_fields} ->
            entry =
              file
              |> Tagging.build_entry(Tagging.file_values(file), changes)
              |> with_pictures(pictures)

            {[entry | entries], kept ++ kept_fields}
        end
      end)

    # An Artwork Change's folder images go back too.
    folder =
      changes
      |> Enum.reverse()
      |> Enum.flat_map(&Cantella.Artwork.Folder.undo(Map.get(&1.details || %{}, "folder", [])))

    plan = entries |> Enum.sort_by(& &1.file.relative_path) |> Tagging.split_writable()
    kept_notice = if kept != [], do: [ngettext_kept(length(kept))], else: []

    Map.merge(plan, %{
      kind:
        if(match?([%{kind: :restore}], changes),
          do: :restore,
          else: if(length(changes) == 1, do: :undo, else: :revert)
        ),
      summary: summary,
      discard: Enum.map(waiting, & &1.id),
      notices: plan.notices ++ kept_notice,
      unchanged: 0,
      folder: folder
    })
  end

  # The pictures to put back when the changes being undone set a file's
  # pictures: those it had before them, if it still has exactly what they
  # wrote; :kept if its pictures changed again since; nil if none were set.
  defp reverse_pictures(file, cfs) do
    case Enum.filter(cfs, &Map.has_key?(&1.instructions, "pictures")) do
      [] ->
        nil

      set ->
        wrote = List.last(set).instructions["pictures"]
        before = hd(set).instructions["pictures_before"]
        path = Path.join(file.storage_root.path, file.relative_path)

        case Cantella.Artwork.Pictures.of(path) do
          {:ok, now} ->
            if same_pictures?(now, wrote), do: %{now: now, before: before}, else: :kept

          _ ->
            :kept
        end
    end
  end

  defp same_pictures?(a, b),
    do: Enum.map(a, &{&1["type"], &1["sha256"]}) == Enum.map(b, &{&1["type"], &1["sha256"]})

  defp with_pictures(entry, %{now: now, before: before}) do
    alias Cantella.Artwork.Pictures

    entry
    |> Map.update!(
      :fields,
      &Map.put(&1, :front_cover, {Pictures.describe(now), Pictures.describe(before)})
    )
    |> Map.update!(:instructions, &Map.merge(&1, %{pictures: before, pictures_before: now}))
  end

  defp with_pictures(entry, _pictures), do: entry

  # For one file, the values to put back, or a whole Tag Snapshot to restore
  # when the change being undone was itself a restore. A snapshot puts back
  # every byte of the file's tags, so it's only used while the file is still
  # exactly as that change left it; after any later write it's kept as it is,
  # rather than losing what was written since.
  defp reverse_file(file, [%TagChangeFile{tag_change: %{kind: kind}, before_snapshot_id: id} = cf])
       when kind in [:restore, :copy_update, :replaygain] and not is_nil(id) do
    if unchanged_since?(file, cf),
      do: {:restore, Repo.get!(TagSnapshots.TagSnapshot, id)},
      else: {%{}, [{file.id, :file}]}
  end

  defp reverse_file(file, cfs) do
    tags = Tagging.tag_values(file)

    # Changes that were whole-file writes have no field values to put back;
    # say the file is kept rather than pass over them silently.
    {changes, kept} = reverse_fields(file, cfs, tags)

    if Enum.any?(cfs, &snapshot_write?/1),
      do: {changes, [{file.id, :file} | kept]},
      else: {changes, kept}
  end

  defp snapshot_write?(%TagChangeFile{tag_change: %{kind: kind}}),
    do: kind in [:restore, :copy_update, :replaygain]

  # True when nothing has been written to the file since the change did.
  defp unchanged_since?(file, %TagChangeFile{after_snapshot_id: nil}), do: file != nil

  defp unchanged_since?(file, %TagChangeFile{after_snapshot_id: id}) do
    case Repo.get(TagSnapshots.TagSnapshot, id) do
      %{file_hash: hash} -> hash == file.file_hash
      nil -> false
    end
  end

  defp reverse_fields(file, cfs, tags) do
    cfs
    |> Enum.flat_map(fn cf -> Map.keys(cf.previous) end)
    |> Enum.uniq()
    |> Enum.reduce({%{}, []}, fn key, {changes, kept} ->
      field = String.to_existing_atom(key)
      first = Enum.find(cfs, &Map.has_key?(&1.previous, key))
      last = cfs |> Enum.reverse() |> Enum.find(&Map.has_key?(&1.changes, key))
      before = Cantella.Tagging.Pending.decode(%{key => first.previous[key]})[field]
      wrote = last && Cantella.Tagging.Pending.decode(%{key => last.changes[key]})[field]

      if Tagging.same_value?(tags[field], wrote),
        do: {Map.put(changes, field, before), kept},
        else: {changes, [{file.id, field} | kept]}
    end)
  end

  defp ngettext_kept(1), do: "1 field was changed again since, so it's kept as it is"
  defp ngettext_kept(n), do: "#{n} fields were changed again since, so they're kept as they are"

  # Every present file that differs from its Baseline goes back to it, and
  # any edits still waiting for those files are dropped.
  defp baseline_plan(subject) do
    entries =
      for file <- subject.files,
          baseline = TagSnapshots.get_baseline(file),
          baseline && baseline.file_hash != file.file_hash,
          do: restore_entry(file, baseline)

    ids = Enum.map(subject.files, & &1.id)

    waiting =
      Repo.all(
        from f in TagChangeFile,
          where: f.audio_file_id in ^ids and f.status in [:unwritten, :conflict],
          select: f.id
      )

    entries
    |> Enum.sort_by(& &1.file.relative_path)
    |> Tagging.split_writable()
    |> Map.merge(%{
      kind: :restore,
      summary: "#{subject.name}: back to how it was found",
      discard: waiting,
      unchanged: length(subject.files) - length(entries)
    })
  end

  defp restore_entry(file, snapshot) do
    %{
      file: file,
      tag_format: Cantella.Tagging.Profile.tag_format(file.format),
      changes: %{},
      fields: %{},
      instructions: %{set: %{}, delete: [], notices: []},
      restore: snapshot
    }
  end

  defp present(files), do: Enum.reject(files, & &1.missing_since)
end
