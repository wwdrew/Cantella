defmodule SongOrbit.TagSnapshots.SkeletonStore do
  @moduledoc """
  Content-addressed storage for skeletons, under the app data directory.

  A skeleton is stored once, at the SHA-256 of its encoding, however many
  Tag Snapshots share it. Files are written to a temporary name and renamed,
  so a stored skeleton is always complete. Skeletons are only deleted once
  no Tag Snapshot uses them (`TagSnapshots.delete_unused_skeletons/1`).

  Encoding, version 1:

      "SOSK" <<1>> <<count::32>> entry*
      entry = <<0, len::64, bytes::binary-size(len)>>   # skeleton bytes
            | <<1, len::64>>                           # len bytes of Audio Payload
  """

  @magic "SOSK"
  @version 1

  @type entry :: {:meta, binary()} | {:audio, pos_integer()}

  @doc "Stores the skeleton if it isn't already. Returns its hash and size."
  @spec put([entry]) :: {:ok, binary(), non_neg_integer()} | {:error, String.t()}
  def put(entries) do
    encoded = encode(entries)
    hash = :crypto.hash(:sha256, encoded)
    path = path(hash)

    if File.exists?(path) do
      {:ok, hash, byte_size(encoded)}
    else
      tmp = "#{path}.#{System.unique_integer([:positive])}.tmp"

      with :ok <- File.mkdir_p(Path.dirname(path)),
           :ok <- File.write(tmp, encoded, [:exclusive]),
           :ok <- File.rename(tmp, path) do
        {:ok, hash, byte_size(encoded)}
      else
        {:error, reason} ->
          File.rm(tmp)
          {:error, "Couldn't store the Tag Snapshot (#{reason})"}
      end
    end
  end

  @doc "Reads a skeleton back, checking it still matches its hash."
  @spec fetch(binary()) :: {:ok, [entry]} | {:error, String.t()}
  def fetch(hash) do
    case File.read(path(hash)) do
      {:ok, encoded} ->
        if :crypto.hash(:sha256, encoded) == hash,
          do: decode(encoded),
          else: {:error, "Stored Tag Snapshot is damaged"}

      {:error, reason} ->
        {:error, "Stored Tag Snapshot can't be read (#{reason})"}
    end
  end

  @doc "Deletes a stored skeleton. Callers make sure nothing uses it."
  def delete(hash) do
    case File.rm(path(hash)) do
      :ok -> :ok
      {:error, :enoent} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Where the skeleton with `hash` lives."
  def path(hash) do
    <<prefix::binary-2, rest::binary>> = Base.encode16(hash, case: :lower)
    Path.join([root(), prefix, rest])
  end

  @doc "The directory holding all skeletons."
  def root, do: Path.join(Application.fetch_env!(:song_orbit, :data_dir), "skeletons")

  defp encode(entries) do
    body =
      Enum.map(entries, fn
        {:meta, bytes} -> [<<0, byte_size(bytes)::64>>, bytes]
        {:audio, len} -> <<1, len::64>>
      end)

    IO.iodata_to_binary([@magic, @version, <<length(entries)::32>>, body])
  end

  defp decode(<<@magic, @version, count::32, body::binary>>), do: decode(body, count, [])
  defp decode(_), do: {:error, "Stored Tag Snapshot has an unknown format"}

  defp decode(<<>>, 0, acc), do: {:ok, Enum.reverse(acc)}

  defp decode(<<0, len::64, bytes::binary-size(len), rest::binary>>, n, acc),
    do: decode(rest, n - 1, [{:meta, bytes} | acc])

  defp decode(<<1, len::64, rest::binary>>, n, acc),
    do: decode(rest, n - 1, [{:audio, len} | acc])

  defp decode(_, _, _), do: {:error, "Stored Tag Snapshot is damaged"}
end
