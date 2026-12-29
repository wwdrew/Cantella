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
  alias Cantella.Catalogue.TagFields
  alias Cantella.Library.{AudioFile, SafeCopy}
  alias Cantella.Media.{FFprobe, Mutagen}

  @folder "Incoming"

  # A file name or media tag that says a record, not a disc or a download.
  @vinyl_name ~r/\b(vinyl|lp|45\s?rpm|33\s?rpm|needle\s?drop)\b|\b(7|10|12)"/i
  @vinyl_media ~r/vinyl|\blp\b|\b(7|10|12)"|shellac|flexi|lathe/i

  @doc "The folder inside a root that brought-in files land in."
  @spec folder() :: String.t()
  def folder, do: @folder

  @doc """
  Whether Cantella manages a file with this name, by its extension. Hidden
  names (such as macOS "._" files) are never accepted.
  """
  @spec audio?(String.t()) :: boolean()
  def audio?(name) do
    base = name |> to_string() |> Path.basename()
    not String.starts_with?(base, ".") and AudioFile.format_for(base) != nil
  end

  @doc """
  The kind a file at `path` is, `"lossless"` or `"lossy"`, by its format; an
  .m4a is looked at, since it may hold lossless ALAC or lossy AAC.
  """
  @spec kind(Path.t(), String.t()) :: String.t()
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
  Why a file would be left out going by its name alone, before it is
  uploaded, or nil. `skip` lists what to leave out: `:lossy` (by format) and
  `:vinyl` (a name that says so). An .m4a can't be told apart by its name, so
  it is judged once uploaded.
  """
  @spec precheck(String.t(), [:lossy | :vinyl]) :: String.t() | nil
  def precheck(name, skip) do
    name = clean(name)
    format = name |> AudioFile.format_for() |> to_string()

    cond do
      :lossy in skip and format not in ["", "m4a"] and
          Import.kind([%{"format" => format, "bit_depth" => nil}]) == "lossy" ->
        "lossy (#{format})"

      :vinyl in skip and Regex.match?(@vinyl_name, name) ->
        "the file name says vinyl"

      true ->
        nil
    end
  end

  @doc """
  Why an uploaded file looks like a vinyl rip, or nil: its name, or the media
  its tags give. A guess: a rip with neither says nothing.
  """
  @spec vinyl_reason(String.t(), String.t()) :: String.t() | nil
  def vinyl_reason(path, name) do
    cond do
      Regex.match?(@vinyl_name, clean(name)) ->
        "the file name says vinyl"

      media = media_tag(path) ->
        if Regex.match?(@vinyl_media, media), do: "its tags give the media as #{media}"

      true ->
        nil
    end
  end

  defp media_tag(path) do
    case Mutagen.read(path) do
      {:ok, %{tags: tags}} -> TagFields.extract(tags).media
      _ -> nil
    end
  end

  @doc """
  Keeps the uploaded file at `tmp_path` under its own `name` in the Incoming
  folder of the root that holds its kind: `{:ok, %{root, kind, path}}`, a
  `{:skipped, why}` when `opts[:skip]` (`:lossy`, `:vinyl`) leaves it out, or
  an `{:error, text}` saying why not. The file is written under a hidden name
  and renamed, so a Scan never reads half of it; a name already there gets
  " (2)" and so on, so nothing is overwritten.
  """
  @spec keep(Scope.t(), Path.t(), String.t(), skip: [:lossy | :vinyl]) ::
          {:ok, %{root: struct(), kind: String.t(), path: Path.t()}}
          | {:skipped, String.t()}
          | {:error, String.t() | :unauthorized}
  def keep(%Scope{} = scope, tmp_path, name, opts \\ []) do
    skip = Keyword.get(opts, :skip, [])

    with :ok <- Authorization.authorize(scope, :edit_library),
         true <- audio?(name) || {:error, "#{clean(name)} isn't an audio file Cantella manages."},
         kind = kind(tmp_path, clean(name)),
         :ok <- not_left_out(kind, tmp_path, name, skip),
         {:ok, root} <- root_for(kind) do
      with {:ok, relative} <- keep_as(tmp_path, root, clean(name)) do
        {:ok, %{root: root, kind: kind, path: Path.join(root.path, relative)}}
      end
    end
  end

  # `SafeCopy` refuses to overwrite, so a name that's taken (even a moment
  # ago, by another upload) gets " (2)", " (3)" and so on.
  defp keep_as(tmp_path, root, name) do
    tmp = ".cantella-intake-#{System.unique_integer([:positive])}"

    Enum.reduce_while(1..10_000, {:error, "Too many files called #{name} already."}, fn n, _ ->
      relative = Path.join(@folder, numbered(name, n))

      # A look first, so a taken name costs nothing; SafeCopy still refuses
      # one that is taken between the look and the copy.
      if match?({:ok, _}, File.lstat(Path.join(root.path, relative))) do
        {:cont, {:error, "Too many files called #{name} already."}}
      else
        case SafeCopy.place(Path.dirname(tmp_path), tmp_path, root.path, relative, tmp) do
          :ok -> {:halt, {:ok, relative}}
          {:error, :taken} -> {:cont, {:error, "Too many files called #{name} already."}}
          {:error, why} -> {:halt, {:error, "Couldn't keep #{name}: #{inspect(why)}"}}
        end
      end
    end)
  end

  defp numbered(name, 1), do: name
  defp numbered(name, n), do: "#{Path.rootname(name)} (#{n})#{Path.extname(name)}"

  defp not_left_out(kind, tmp_path, name, skip) do
    vinyl = if :vinyl in skip, do: vinyl_reason(tmp_path, name)

    cond do
      :lossy in skip and kind == "lossy" -> {:skipped, "lossy"}
      vinyl -> {:skipped, "looks like a vinyl rip: #{vinyl}"}
      true -> :ok
    end
  end

  defp root_for(kind) do
    case Import.root(kind) do
      nil -> {:error, "No Storage Root takes #{kind} files. Set one up in Settings first."}
      root -> {:ok, root}
    end
  end

  @doc "Scans each root files were kept in, once."
  @spec scan([struct()]) :: :ok
  def scan(roots), do: roots |> Enum.uniq_by(& &1.id) |> Enum.each(&Library.queue_scan/1)

  # Only the file's own name: never a folder, whatever the browser sent.
  defp clean(name) do
    name
    |> to_string()
    |> String.replace(~r/[\x00-\x1f\x7f]/, "")
    |> String.replace("\\", "/")
    |> Path.basename()
  end
end
