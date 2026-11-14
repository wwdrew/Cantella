defmodule SongOrbit.TagSnapshots do
  @moduledoc """
  Tag Snapshots: complete, recoverable copies of everything in an Audio File
  except its Audio Payload (ADR-0001).

  A snapshot is the file's skeleton plus the SHA-256 of its Audio Payload.
  Restoring puts the skeleton back around a file's current audio, and is
  refused unless that audio still has the same hash. No tag tool is
  involved, so tags SongOrbit doesn't understand come back byte for byte.
  """

  import Ecto.Query

  alias SongOrbit.Repo
  alias SongOrbit.Library.AudioFile
  alias SongOrbit.Media.Container
  alias SongOrbit.TagSnapshots.{SkeletonStore, TagSnapshot}

  @chunk 1024 * 1024

  @type capture :: %{
          container: :flac | :mp3 | :mp4 | :ogg,
          file_size: non_neg_integer(),
          file_hash: binary(),
          audio_hash: binary(),
          skeleton_hash: binary(),
          skeleton_size: non_neg_integer()
        }

  @doc "The fields of a capture, which every Tag Snapshot holds."
  def capture_fields,
    do: ~w(container file_size file_hash audio_hash skeleton_hash skeleton_size)a

  @doc """
  Reads the file at `path` once: hashes the whole file and its Audio
  Payload, and stores its skeleton. `format` is the Audio File's format.
  Fails if the file can't be split or changes while it is being read.
  """
  @spec capture(String.t(), atom()) :: {:ok, capture} | {:error, String.t()}
  def capture(path, format) do
    with {:ok, before} <- File.stat(path, time: :posix),
         {:ok, split} <- Container.split(path, format),
         {:ok, read} <- read_segments(path, split.segments),
         :ok <- unchanged(path, before),
         {:ok, skeleton_hash, skeleton_size} <- SkeletonStore.put(read.skeleton) do
      {:ok,
       %{
         container: split.container,
         file_size: split.size,
         file_hash: read.file_hash,
         audio_hash: read.audio_hash,
         skeleton_hash: skeleton_hash,
         skeleton_size: skeleton_size
       }}
    end
    |> describe_error("Can't be read")
  end

  @doc """
  Records `capture` as the Audio File's baseline Tag Snapshot, unless it
  already has one. The baseline is never replaced.
  """
  def record_baseline(%AudioFile{id: id}, capture) do
    %TagSnapshot{audio_file_id: id, kind: :baseline}
    |> Ecto.Changeset.change(capture)
    |> Repo.insert(
      on_conflict: :nothing,
      conflict_target: {:unsafe_fragment, "(audio_file_id) WHERE kind = 'baseline'"}
    )
  end

  @doc "Records `capture` as a new Tag Snapshot of the Audio File."
  def record(%AudioFile{id: id}, kind, capture) when kind != :baseline do
    %TagSnapshot{audio_file_id: id, kind: kind}
    |> Ecto.Changeset.change(capture)
    |> Repo.insert()
  end

  @doc """
  The Tag Snapshot of the file exactly as captured, recording one if there
  isn't one yet: what a write can always go back to.
  """
  def ensure(%AudioFile{id: id} = file, capture) do
    existing =
      Repo.one(
        from s in TagSnapshot,
          where: s.audio_file_id == ^id and s.file_hash == ^capture.file_hash,
          order_by: [desc: s.inserted_at],
          limit: 1
      )

    if existing, do: {:ok, existing}, else: record(file, :tags_changed, capture)
  end

  def get_baseline(%AudioFile{id: id}) do
    Repo.one(from s in TagSnapshot, where: s.audio_file_id == ^id and s.kind == :baseline)
  end

  @doc """
  Writes `snapshot`'s file to `dest`, using the Audio Payload of the file at
  `source`. `source` and `dest` may be the same path; `dest` is only
  replaced once the result has been verified against the snapshot.

  Refuses with `:audio_changed` when the source's Audio Payload doesn't
  match the snapshot's.
  """
  @spec restore(TagSnapshot.t(), String.t(), String.t()) ::
          :ok | {:error, :audio_changed | String.t()}
  def restore(%TagSnapshot{} = snapshot, source, dest) do
    with {:ok, split} <- Container.split(source, snapshot.container),
         {:ok, read} <- read_segments(source, split.segments, false),
         :ok <- same_audio(read.audio_hash, snapshot.audio_hash),
         {:ok, skeleton} <- SkeletonStore.fetch(snapshot.skeleton_hash),
         {:ok, %{mode: mode}} <- File.stat(source) do
      audio = for {:audio, off, len} <- split.segments, do: {off, len}
      write_restored(skeleton, source, audio, {dest, mode}, snapshot.file_hash)
    end
    |> describe_error("Couldn't restore")
  end

  @doc """
  Deletes the stored skeletons among `hashes` that no Tag Snapshot uses any
  more, e.g. after a Storage Root is forgotten.
  """
  def delete_unused_skeletons(hashes) do
    used =
      Repo.all(from s in TagSnapshot, where: s.skeleton_hash in ^hashes, select: s.skeleton_hash)

    Enum.each(hashes -- used, &SkeletonStore.delete/1)
  end

  defp describe_error({:error, reason}, prefix) when is_atom(reason) and reason != :audio_changed,
    do: {:error, "#{prefix} (#{reason})"}

  defp describe_error(result, _prefix), do: result

  defp same_audio(hash, hash), do: :ok
  defp same_audio(_current, _snapshot), do: {:error, :audio_changed}

  defp unchanged(path, before) do
    case File.stat(path, time: :posix) do
      {:ok, %{size: size, mtime: mtime}} when size == before.size and mtime == before.mtime -> :ok
      _ -> {:error, "Changed while being read"}
    end
  end

  # One pass over the file, in order. Keeps skeleton bytes only if asked.
  defp read_segments(path, segments, keep_skeleton? \\ true) do
    with_file(path, [:read], fn io ->
      initial = %{
        skeleton: [],
        file_hash: :crypto.hash_init(:sha256),
        audio_hash: :crypto.hash_init(:sha256)
      }

      acc =
        Enum.reduce(segments, initial, fn
          {:meta, off, len}, acc ->
            bytes = pread!(io, off, len)
            skeleton = if keep_skeleton?, do: [{:meta, bytes} | acc.skeleton], else: acc.skeleton
            %{acc | skeleton: skeleton, file_hash: :crypto.hash_update(acc.file_hash, bytes)}

          {:audio, off, len}, acc ->
            {file_hash, audio_hash} =
              each_chunk(io, off, len, {acc.file_hash, acc.audio_hash}, fn data, {f, a} ->
                {:crypto.hash_update(f, data), :crypto.hash_update(a, data)}
              end)

            %{
              acc
              | skeleton: [{:audio, len} | acc.skeleton],
                file_hash: file_hash,
                audio_hash: audio_hash
            }
        end)

      {:ok,
       %{
         skeleton: Enum.reverse(acc.skeleton),
         file_hash: :crypto.hash_final(acc.file_hash),
         audio_hash: :crypto.hash_final(acc.audio_hash)
       }}
    end)
  end

  # Writes beside `dest` under a dot-name (which Scans skip), then renames.
  defp write_restored(skeleton, source, audio, {dest, mode}, file_hash) do
    tmp =
      Path.join(
        Path.dirname(dest),
        ".#{Path.basename(dest)}.#{System.unique_integer([:positive])}.restoring"
      )

    result =
      with_file(source, [:read], fn src ->
        with_file(tmp, [:write, :exclusive], fn out ->
          {_audio, hash} =
            Enum.reduce(skeleton, {audio, :crypto.hash_init(:sha256)}, fn
              {:meta, bytes}, {audio, hash} ->
                write!(out, bytes)
                {audio, :crypto.hash_update(hash, bytes)}

              {:audio, len}, {audio, hash} ->
                copy_audio(src, out, audio, len, hash)
            end)

          if :crypto.hash_final(hash) == file_hash,
            do: :ok,
            else: {:error, "Restored file didn't match the Tag Snapshot"}
        end)
      end)

    with :ok <- result, :ok <- File.chmod(tmp, mode), :ok <- File.rename(tmp, dest) do
      :ok
    else
      error ->
        File.rm(tmp)
        error
    end
  end

  # Copies `want` bytes from the front of the source's audio ranges.
  defp copy_audio(_src, _out, audio, 0, hash), do: {audio, hash}

  defp copy_audio(src, out, [{off, len} | rest], want, hash) do
    n = Enum.min([len, want, @chunk])
    data = pread!(src, off, n)
    write!(out, data)
    audio = if n == len, do: rest, else: [{off + n, len - n} | rest]
    copy_audio(src, out, audio, want - n, :crypto.hash_update(hash, data))
  end

  defp each_chunk(_io, _off, 0, acc, _fun), do: acc

  defp each_chunk(io, off, len, acc, fun) do
    n = min(len, @chunk)
    data = pread!(io, off, n)
    each_chunk(io, off + n, len - n, fun.(data, acc), fun)
  end

  defp pread!(io, off, len) do
    case :file.pread(io, off, len) do
      {:ok, data} when byte_size(data) == len -> data
      _ -> throw({:io_failed, "Changed while being read"})
    end
  end

  defp write!(io, data) do
    case :file.write(io, data) do
      :ok -> :ok
      {:error, reason} -> throw({:io_failed, "Couldn't write the file (#{reason})"})
    end
  end

  defp with_file(path, modes, fun) do
    case :file.open(path, [:raw, :binary | modes]) do
      {:ok, io} ->
        try do
          fun.(io)
        catch
          {:io_failed, message} -> {:error, message}
        after
          :file.close(io)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end
end
