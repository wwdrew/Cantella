defmodule Cantella.Catalogue.TitleClash do
  @moduledoc """
  Tracks whose title tag and file name name different songs, so one of
  them is wrong. A file called `13 Ich Bin Ein Auslander (Die Krupps
  Mix).flac` whose title tag says "C.P.I. #2" is the kind: Cantella reads
  the tags, so the track shows under the wrong title and the real one
  looks missing.

  Names are compared by their letters and digits alone, ignoring case and
  accents, since file names drop or swap characters that can't be in them.
  A file name that only adds to the title, or the title to it (a disc
  number before the track number, say), is not a clash. Read-only: nothing is stored or written.
  """

  import Ecto.Query

  alias Cantella.Library.AudioFile
  alias Cantella.Repo
  alias Cantella.Tagging

  @doc "The Release's clashing files, `[%{file, title, name}]`."
  def for_release(release_id) do
    from(f in AudioFile,
      join: t in Cantella.Catalogue.Track,
      on: t.id == f.track_id,
      where: t.release_id == ^release_id and is_nil(f.missing_since) and is_nil(f.recycled_at),
      order_by: f.relative_path
    )
    |> Repo.all()
    |> Enum.flat_map(fn file ->
      title = Tagging.file_values(file)[:title]
      name = name_of(file.relative_path)

      if clash?(title, name), do: [%{file: file, title: title, name: name}], else: []
    end)
  end

  @doc "Whether a title tag and a file name's title name different songs."
  def clash?(title, name) when is_binary(title) and is_binary(name) do
    a = letters(title)
    b = letters(name)

    a != "" and b != "" and not String.contains?(a, b) and not String.contains?(b, a) and
      overlap(title, name) < 0.5
  end

  def clash?(_title, _name), do: false

  @doc "The title part of a file name: no folder, extension, or leading track and disc numbers."
  def name_of(relative_path) do
    relative_path
    |> Path.basename()
    |> Path.rootname()
    |> String.replace(~r/^\s*\d+(\s*[-._]\s*\d+)?\s*[-._ ]\s*/u, "")
    |> case do
      "" -> nil
      name -> if generic?(name), do: nil, else: name
    end
  end

  # "track1", "Audio Track 05": a number, not a title, so nothing to compare.
  defp generic?(name),
    do: Regex.match?(~r/^(audio\s*)?(track|disc|cd)\s*\d*$/iu, String.trim(name))

  # The share of the shorter title's words that the other also has, so
  # "fix_me_up-fwyh" matches "Fix Me Up" and "&" matches "and", but one
  # song's words never match another's.
  defp overlap(a, b) do
    {x, y} = {words(a), words(b)}
    smaller = min(MapSet.size(x), MapSet.size(y))

    if smaller == 0,
      do: 1.0,
      else: MapSet.size(MapSet.intersection(x, y)) / smaller
  end

  defp words(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.downcase()
    |> String.replace("&", " and ")
    |> then(&Regex.scan(~r/[\p{L}\p{N}]+/u, &1))
    |> List.flatten()
    |> MapSet.new()
  end

  defp letters(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/[^\p{L}\p{N}]+/u, "")
    |> String.downcase()
  end
end
