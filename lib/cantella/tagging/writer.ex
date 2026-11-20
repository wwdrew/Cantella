defmodule Cantella.Tagging.Writer do
  @moduledoc false
  # Safe tag-write cycle: snapshot → temp write → verify → payload check → swap.
  # Called from `Cantella.Tagging.perform_change/1`.

  alias Cantella.{Repo, TagSnapshots}
  alias Cantella.Library.{AudioFile, FileHistory}
  alias Cantella.Media.Mutagen
  alias Cantella.Tagging.{Profile, TagChangeFile}

  @doc false
  def write_file(%TagChangeFile{} = change_file) do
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
           :ok <-
             if(Profile.writable_format?(file.format),
               do: :ok,
               else: {:error, "Tag writing for this format isn't supported yet"}
             ),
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
  @doc false
  def restore_file(%TagChangeFile{} = change_file) do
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
  # Keys are compared case-insensitively (APEv2 treats "Album Artist" and
  # "ALBUM ARTIST" as the same item).
  defp verify(tags, set, delete) do
    read = Map.new(tags, fn {key, values} -> {String.downcase(key), values} end)
    written = MapSet.new(Map.keys(set), &String.downcase/1)

    mismatch =
      Enum.find(set, fn {key, values} -> read[String.downcase(key)] != expected(key, values) end)

    leftover =
      Enum.find(delete, fn key ->
        lower = String.downcase(key)
        Map.has_key?(read, lower) and not MapSet.member?(written, lower)
      end)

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
end
