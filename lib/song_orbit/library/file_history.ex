defmodule SongOrbit.Library.FileHistory do
  @moduledoc """
  Works out what happened to an Audio File between two reads, and records it
  as Audio File Versions (spec §6, §8).

  The Audio Payload hash decides (ADR-0001):

    * never hashed, and a missing Audio File has the same audio: **moved**,
      so that older Audio File takes the new path and keeps its history.
      Only when there's one such file, or one that's identical; otherwise
      it's a possible move for a User to decide
    * never hashed otherwise: **first seen**, with a baseline Tag Snapshot
    * same audio, different file: **tags changed**, with a new Tag Snapshot
    * different audio: **audio changed**, flagged for review with a new
      Tag Snapshot; never treated as the same recording automatically
  """

  import Ecto.Query

  alias SongOrbit.Repo
  alias SongOrbit.Library.{AudioFile, AudioFileVersion}
  alias SongOrbit.TagSnapshots

  # How recently a file must have been first seen for a file going missing
  # to be joined to it as a move.
  @move_window_days 30

  # What a file found at its new place hands over to the older Audio File.
  @taken_over AudioFile.__schema__(:fields) --
                [
                  :id,
                  :inserted_at,
                  :updated_at,
                  :first_seen_at,
                  :missing_since,
                  :audio_changed_at,
                  :recording_id,
                  :catalogued_at
                ]

  @doc """
  Saves freshly read details for `file` and records what changed. `capture`
  is nil when no Tag Snapshot could be taken. Returns the saved Audio File,
  which is an older one if this turned out to be a move.
  """
  def record_read(%AudioFile{} = file, changes, capture) do
    Repo.transact(fn -> {:ok, record(file, changes, capture)} end)
  end

  @doc "Versions for the Audio File, newest first."
  def list_versions(%AudioFile{id: id}) do
    Repo.all(
      from v in AudioFileVersion,
        where: v.audio_file_id == ^id,
        order_by: [desc: v.inserted_at]
    )
  end

  @doc "Records the same kind of Version for many Audio Files: `[{id, relative_path}]`."
  def add_versions(kind, files, details \\ %{}) do
    now = DateTime.utc_now()

    files
    |> Enum.map(fn {id, path} ->
      %{
        id: Ecto.UUID.generate(),
        audio_file_id: id,
        kind: kind,
        relative_path: path,
        details: details,
        inserted_at: now
      }
    end)
    |> Enum.chunk_every(1000)
    |> Enum.each(&Repo.insert_all(AudioFileVersion, &1))
  end

  def add_version!(%AudioFile{} = file, kind, opts \\ []) do
    Repo.insert!(%AudioFileVersion{
      audio_file_id: file.id,
      kind: kind,
      relative_path: file.relative_path,
      details: Keyword.get(opts, :details, %{}),
      tag_snapshot_id: opts[:snapshot] && opts[:snapshot].id
    })
  end

  defp record(file, changes, nil), do: update!(file, changes)

  defp record(%AudioFile{audio_hash: nil} = file, changes, capture) do
    case moved_from(file, capture) do
      nil -> first_seen(file, changes, capture)
      old -> old |> move!(file) |> compare(changes, capture)
    end
  end

  defp record(file, changes, capture), do: compare(file, changes, capture)

  defp first_seen(file, changes, capture) do
    file = update!(file, changes)
    {:ok, _} = TagSnapshots.record_baseline(file, capture)
    add_version!(file, :first_seen, snapshot: TagSnapshots.get_baseline(file))
    file
  end

  # `file` still holds the hashes from its previous read.
  defp compare(file, changes, capture) do
    cond do
      capture.audio_hash != file.audio_hash ->
        changes = Map.put(changes, :audio_changed_at, DateTime.utc_now(:second))
        changed!(file, changes, capture, :audio_changed)

      capture.file_hash != file.file_hash ->
        SongOrbit.Tagging.Pending.conflict!(file.id)
        tags_changed_outside!(file, changes, capture)

      true ->
        update!(file, changes)
    end
  end

  # Recorded as a Tag Change too, with a field diff that can be undone.
  defp tags_changed_outside!(before, changes, capture) do
    file = update!(before, changes)
    {:ok, snapshot} = TagSnapshots.record(file, :tags_changed, capture)
    change_id = SongOrbit.Tagging.OutsideEdit.record!(before, file, snapshot)

    add_version!(file, :tags_changed,
      snapshot: snapshot,
      details: %{"tag_change_id" => change_id}
    )

    file
  end

  defp changed!(file, changes, capture, kind) do
    file = update!(file, changes)
    {:ok, snapshot} = TagSnapshots.record(file, kind, capture)
    add_version!(file, kind, snapshot: snapshot)
    file
  end

  # The missing Audio File with the same audio, if there's no doubt which:
  # the only one, or the only identical one.
  defp moved_from(file, capture) do
    candidates =
      Repo.all(
        from f in AudioFile,
          where:
            f.id != ^file.id and not is_nil(f.missing_since) and
              f.audio_hash == ^capture.audio_hash,
          lock: "FOR UPDATE"
      )

    case candidates do
      [old] ->
        old

      several ->
        case Enum.filter(several, &(&1.file_hash == capture.file_hash)) do
          [old] -> old
          _ -> nil
        end
    end
  end

  @doc """
  Joins Audio Files that just went missing to files first seen recently
  with the same audio: moves noticed at the new place first, e.g. when the
  new Storage Root was scanned before the old one. Only joins when there's
  exactly one of each; anything else is left as a possible move. Returns
  the Audio Files that took over a new place.
  """
  def join_moves(missing_ids) do
    Repo.all(from f in AudioFile, where: f.id in ^missing_ids and not is_nil(f.audio_hash))
    |> Enum.flat_map(fn old ->
      missing_twins =
        Repo.aggregate(
          from(f in AudioFile,
            where: f.audio_hash == ^old.audio_hash and not is_nil(f.missing_since)
          ),
          :count
        )

      candidates =
        Repo.all(
          from f in possible_moves(),
            where: f.audio_hash == ^old.audio_hash and f.first_seen_at > ^old.last_seen_at
        )

      case {missing_twins, candidates} do
        {1, [new]} ->
          {:ok, old} = Repo.transact(fn -> {:ok, take_over!(old, new)} end)
          [old]

        _ ->
          []
      end
    end)
  end

  @doc """
  Present Audio Files that may be missing files moved elsewhere: first seen
  recently, with no other history, and sharing their audio with a missing
  Audio File last seen before they appeared. A file seen alongside the
  missing one is a copy, not a move.
  """
  def possible_moves do
    since = DateTime.add(DateTime.utc_now(), -@move_window_days, :day)

    from f in AudioFile,
      as: :new,
      where:
        is_nil(f.missing_since) and f.first_seen_at >= ^since and not is_nil(f.audio_hash) and
          exists(
            from m in AudioFile,
              where:
                m.audio_hash == parent_as(:new).audio_hash and m.id != parent_as(:new).id and
                  not is_nil(m.missing_since) and m.last_seen_at < parent_as(:new).first_seen_at
          ) and
          not exists(
            from v in AudioFileVersion,
              where: v.audio_file_id == parent_as(:new).id and v.kind != :first_seen
          )
  end

  @doc "The missing Audio Files `file` may have been moved from."
  def moved_from_candidates(%AudioFile{} = file) do
    if Repo.exists?(where(possible_moves(), [f], f.id == ^file.id)) do
      Repo.all(
        from f in AudioFile,
          where:
            f.audio_hash == ^file.audio_hash and f.id != ^file.id and
              not is_nil(f.missing_since) and f.last_seen_at < ^file.first_seen_at,
          order_by: [desc: f.missing_since],
          preload: :storage_root
      )
    else
      []
    end
  end

  @doc """
  Records that `new` is `old` moved: `old` keeps its identity and history
  and takes over `new`'s place and details; `new` is deleted. A difference
  in tags is recorded as tags changed. Both must be a possible move.
  """
  def take_over!(%AudioFile{} = old, %AudioFile{} = new) do
    baseline = TagSnapshots.get_baseline(new)
    from = move_details(old, new)

    Repo.delete!(new)

    old_file_hash = old.file_hash

    old =
      old
      |> Ecto.Changeset.change(Map.take(new, @taken_over))
      |> Ecto.Changeset.change(missing_since: nil, catalogued_at: nil)
      |> Repo.update!()

    add_version!(old, :moved, details: from)

    if baseline && baseline.file_hash != old_file_hash do
      capture = Map.take(baseline, TagSnapshots.capture_fields())
      {:ok, snapshot} = TagSnapshots.record(old, :tags_changed, capture)
      add_version!(old, :tags_changed, snapshot: snapshot)
    end

    old
  end

  defp move_details(old, new) do
    from = %{"from" => old.relative_path}

    if old.storage_root_id == new.storage_root_id,
      do: from,
      else: Map.put(from, "from_storage_root_id", old.storage_root_id)
  end

  # The older Audio File takes over the new row's place on disk.
  defp move!(old, new) do
    from = move_details(old, new)
    Repo.delete!(new)

    old =
      old
      |> Ecto.Changeset.change(
        Map.take(new, [:storage_root_id, :relative_path, :format, :size, :mtime, :last_seen_at])
      )
      |> Ecto.Changeset.change(missing_since: nil)
      |> Repo.update!()

    add_version!(old, :moved, details: from)
    old
  end

  defp update!(file, changes), do: file |> Ecto.Changeset.change(changes) |> Repo.update!()
end
