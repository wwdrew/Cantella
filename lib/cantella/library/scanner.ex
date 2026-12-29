defmodule Cantella.Library.Scanner do
  @moduledoc """
  Walks a Storage Root and reports the Audio Files in it.

  Only reads filesystem metadata (ADR-0004: stat first); file contents are
  read by later stages. Never writes anything.
  """

  alias Cantella.Library.AudioFile

  @type file :: %{
          relative_path: String.t(),
          format: atom(),
          size: non_neg_integer(),
          mtime: DateTime.t()
        }

  # `directory?` problems mean part of the tree went unseen, so absence from
  # this walk says nothing about whether a file still exists.
  @type problem :: %{path: String.t(), reason: String.t(), directory?: boolean()}

  @doc """
  Walks `root`. `on_progress` is called with the number of Audio Files found
  so far, after each one.
  """
  @spec walk(String.t(), (non_neg_integer() -> any())) ::
          {:ok, %{files: [file], problems: [problem]}} | {:error, atom()}
  def walk(root, on_progress \\ fn _found -> :ok end) do
    with {:ok, _} <- File.ls(root) do
      acc = walk_dir(root, "", %{files: [], problems: [], found: 0, on_progress: on_progress})
      {:ok, %{files: Enum.reverse(acc.files), problems: Enum.reverse(acc.problems)}}
    end
  end

  defp walk_dir(root, rel, acc) do
    case File.ls(Path.join(root, rel)) do
      {:ok, names} ->
        names |> Enum.sort() |> Enum.reduce(acc, &visit(root, join(rel, &1), &1, &2))

      {:error, reason} ->
        problem(acc, rel, describe(reason), true)
    end
  end

  # Dotfiles include macOS "._name.flac" AppleDouble files, which look like
  # audio but aren't, and our own write probes.
  defp visit(_root, _rel, "." <> _, acc), do: acc

  defp visit(root, rel, name, acc) do
    path = Path.join(root, rel)

    case File.lstat(path, time: :posix) do
      {:ok, %{type: :directory}} ->
        if String.valid?(rel),
          do: walk_dir(root, rel, acc),
          else: problem(acc, rel, "Folder name isn't valid UTF-8, so it was skipped", true)

      {:ok, %{type: :regular} = stat} ->
        file(acc, rel, name, stat)

      {:ok, %{type: :symlink}} ->
        if File.dir?(path) or AudioFile.format_for(name),
          do: problem(acc, rel, "Symbolic link, not followed", File.dir?(path)),
          else: acc

      {:ok, _device_or_socket} ->
        acc

      # What it was can't be told, and if it was a folder everything under
      # it went unseen: so absence from this walk proves nothing.
      {:error, reason} ->
        problem(acc, rel, describe(reason), true)
    end
  end

  defp file(acc, rel, name, stat) do
    case AudioFile.format_for(name) do
      nil ->
        acc

      _format when stat.access not in [:read, :read_write] ->
        problem(acc, rel, "Not readable by the app", false)

      format ->
        if String.valid?(rel) do
          file = %{
            relative_path: rel,
            format: format,
            size: stat.size,
            mtime: DateTime.from_unix!(stat.mtime)
          }

          found = acc.found + 1
          acc.on_progress.(found)
          %{acc | files: [file | acc.files], found: found}
        else
          problem(acc, rel, "File name isn't valid UTF-8, so it was skipped", false)
        end
    end
  end

  defp problem(acc, rel, reason, directory?) do
    problem = %{path: String.replace_invalid(rel), reason: reason, directory?: directory?}
    %{acc | problems: [problem | acc.problems]}
  end

  defp join("", name), do: name
  defp join(rel, name), do: rel <> "/" <> name

  @doc false
  def describe(:enoent), do: "Doesn't exist"
  def describe(:eacces), do: "Not readable by the app"
  def describe(:enotdir), do: "Not a folder"
  def describe(reason), do: "Can't be read (#{inspect(reason)})"
end
