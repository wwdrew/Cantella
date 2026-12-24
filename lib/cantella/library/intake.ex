defmodule Cantella.Library.Intake do
  @moduledoc """
  Files brought in through the browser (a drag and drop), kept in the Storage
  Root that holds their kind: lossless files in the one that holds lossless,
  lossy files in the one that holds lossy, the same roots Acquisition imports
  to. Each lands untouched in an `Incoming` folder inside that root, ready for
  the Scan that follows, and is never renamed or filed by Cantella: that is
  left to the usual rename and move step, with its preview.
  """

  alias Cantella.{Authorization, Library}
  alias Cantella.Accounts.Scope
  alias Cantella.Acquisition.Import
  alias Cantella.Library.AudioFile
  alias Cantella.Media.FFprobe

  @folder "Incoming"

  @doc "The folder inside a root that brought-in files land in."
  def folder, do: @folder

  @doc """
  Whether Cantella manages a file with this name, by its extension. Hidden
  names (such as macOS "._" files) are never accepted.
  """
  def audio?(name) do
    base = name |> to_string() |> Path.basename()
    not String.starts_with?(base, ".") and AudioFile.format_for(base) != nil
  end

  @doc """
  The kind a file at `path` is, `"lossless"` or `"lossy"`, by its format; an
  .m4a is looked at, since it may hold lossless ALAC or lossy AAC.
  """
  def kind(path, name) do
    format = name |> AudioFile.format_for() |> to_string()

    bit_depth =
      if format == "m4a",
        do: with({:ok, info} <- FFprobe.probe(path), do: info[:bit_depth])

    case Import.kind([%{"format" => format, "bit_depth" => bit_depth}]) do
      kind when kind in ["lossless", "lossy"] -> kind
      _ -> "lossy"
    end
  end

  @doc """
  Keeps the uploaded file at `tmp_path` under its own `name` in the Incoming
  folder of the root that holds its kind: `{:ok, %{root, kind, path}}`, or an
  `{:error, text}` saying why not. The file is written under a hidden name
  and renamed, so a Scan never reads half of it; a name already there gets
  " (2)" and so on, so nothing is overwritten.
  """
  def keep(%Scope{} = scope, tmp_path, name) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         true <- audio?(name) || {:error, "#{clean(name)} isn't an audio file Cantella manages."},
         kind = kind(tmp_path, clean(name)),
         {:ok, root} <- root_for(kind) do
      folder = Path.join(root.path, @folder)
      dest = free_path(folder, clean(name))
      File.mkdir_p!(folder)
      partial = Path.join(folder, ".cantella-intake-#{System.unique_integer([:positive])}")
      File.cp!(tmp_path, partial)
      File.rename!(partial, dest)
      {:ok, %{root: root, kind: kind, path: dest}}
    end
  end

  defp root_for(kind) do
    case Import.root(kind) do
      nil -> {:error, "No Storage Root takes #{kind} files. Set one up in Settings first."}
      root -> {:ok, root}
    end
  end

  @doc "Scans each root files were kept in, once."
  def scan(roots), do: roots |> Enum.uniq_by(& &1.id) |> Enum.each(&Library.queue_scan/1)

  # Only the file's own name: never a folder, whatever the browser sent.
  defp clean(name), do: name |> to_string() |> String.replace("\\", "/") |> Path.basename()

  defp free_path(folder, name) do
    path = Path.join(folder, name)

    if File.exists?(path),
      do: Enum.find_value(2..10_000, &candidate(folder, name, &1)),
      else: path
  end

  defp candidate(folder, name, n) do
    path = Path.join(folder, "#{Path.rootname(name)} (#{n})#{Path.extname(name)}")
    if File.exists?(path), do: nil, else: path
  end
end
