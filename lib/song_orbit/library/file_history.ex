defmodule SongOrbit.Library.FileHistory do
  @moduledoc """
  Works out what happened to an Audio File between two reads, and records it
  as Audio File Versions (spec §6, §8).

  The Audio Payload hash decides (ADR-0001):

    * never hashed, and a missing Audio File has the same audio: **moved**,
      so that older Audio File takes the new path and keeps its history
    * never hashed otherwise: **first seen**, with a baseline Tag Snapshot
    * same audio, different file: **tags changed**, with a new Tag Snapshot
    * different audio: **audio changed**, flagged for review with a new
      Tag Snapshot; never treated as the same recording automatically
  """

  import Ecto.Query

  alias SongOrbit.Repo
  alias SongOrbit.Library.{AudioFile, AudioFileVersion}
  alias SongOrbit.TagSnapshots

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
        changed!(file, changes, capture, :tags_changed)

      true ->
        update!(file, changes)
    end
  end

  defp changed!(file, changes, capture, kind) do
    file = update!(file, changes)
    {:ok, snapshot} = TagSnapshots.record(file, kind, capture)
    add_version!(file, kind, snapshot: snapshot)
    file
  end

  # A missing Audio File with the same audio. Prefers an identical file,
  # then the one that went missing most recently.
  defp moved_from(file, capture) do
    Repo.one(
      from f in AudioFile,
        where:
          f.id != ^file.id and not is_nil(f.missing_since) and
            f.audio_hash == ^capture.audio_hash,
        order_by: [
          desc: fragment("? = ?", f.file_hash, ^capture.file_hash),
          desc: f.missing_since,
          asc: f.id
        ],
        limit: 1,
        lock: "FOR UPDATE"
    )
  end

  # The older Audio File takes over the new row's place on disk.
  defp move!(old, new) do
    from = %{"from" => old.relative_path}

    from =
      if old.storage_root_id == new.storage_root_id,
        do: from,
        else: Map.put(from, "from_storage_root_id", old.storage_root_id)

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
