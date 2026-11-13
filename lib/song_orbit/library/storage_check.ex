defmodule SongOrbit.Library.StorageCheck do
  @moduledoc """
  Checks what SongOrbit can actually do with a directory.

  Writability is tested by creating and deleting a probe file, because mode
  bits lie on network mounts (e.g. NFS with root_squash).
  """

  @type t :: %{status: :ok | :read_only | :unavailable, reason: String.t() | nil}

  @spec check(String.t()) :: t
  def check(path) do
    with {:ok, %File.Stat{type: :directory}} <- File.stat(path),
         {:ok, _entries} <- File.ls(path) do
      if writable?(path),
        do: %{status: :ok, reason: nil},
        else: %{
          status: :read_only,
          reason: "Not writable by the app, so tags can't be written here"
        }
    else
      {:ok, %File.Stat{}} -> %{status: :unavailable, reason: "Not a directory"}
      {:error, :enoent} -> %{status: :unavailable, reason: "Doesn't exist"}
      {:error, :eacces} -> %{status: :unavailable, reason: "Not readable by the app"}
      {:error, reason} -> %{status: :unavailable, reason: "Can't be read (#{reason})"}
    end
  end

  defp writable?(dir) do
    probe = Path.join(dir, ".songorbit-write-check-#{System.unique_integer([:positive])}")

    case File.write(probe, "", [:exclusive]) do
      :ok ->
        File.rm(probe)
        true

      {:error, _} ->
        false
    end
  end
end
