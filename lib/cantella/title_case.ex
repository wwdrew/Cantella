defmodule Cantella.TitleCase do
  @moduledoc """
  Title Case for album and track titles (#169): every word starts with a
  capital, "Cowboys From Hell", not "Cowboys from Hell". Pure; the Editor's
  choice of when to use it is `Cantella.Casing`.

  What it leaves as it finds it, because changing it would be a mistake:

    * a word already in capitals ("MTV", "II", "AC/DC")
    * a word with a capital inside it ("deadmau5", "McCartney", "iTunes")
    * a word that starts with a digit ("3rd", "1990s")
    * a bracketed "(feat. X)", "(featuring X)" or "(ft. X)"
    * anything in the Editor's exceptions, in the spelling they gave
  """

  @feat ~r/[(\[]\s*(?:feat|featuring|ft)\b[^)\]]*[)\]]/iu

  @doc "`title` in Title Case, keeping `exceptions` (a list of spellings) as written."
  def convert(title, exceptions \\ [])

  def convert(nil, _exceptions), do: nil

  def convert(title, exceptions) when is_binary(title) do
    {text, kept} = protect(title, exceptions)

    text
    |> String.split(~r/(\s+)/u, include_captures: true)
    |> Enum.map_join(&word/1)
    |> restore(kept)
  end

  # Swaps the parts that stay as they are for markers, so the rest is
  # converted around them.
  defp protect(title, exceptions) do
    feats = @feat |> Regex.scan(title) |> List.flatten()

    phrases =
      exceptions
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.sort_by(&(-String.length(&1)))

    keep =
      Enum.map(feats, &{Regex.escape(&1), &1}) ++
        Enum.map(
          phrases,
          &{"(?<![\\p{L}\\p{N}])" <> Regex.escape(&1) <> "(?![\\p{L}\\p{N}])", &1}
        )

    keep
    |> Enum.reduce({title, []}, fn {pattern, spelling}, {text, kept} ->
      regex = Regex.compile!(pattern, "iu")

      if Regex.match?(regex, text) do
        marker = marker(length(kept))
        {Regex.replace(regex, text, marker, global: false), kept ++ [{marker, spelling}]}
      else
        {text, kept}
      end
    end)
  end

  defp marker(n), do: <<0xE000 + n::utf8>>

  defp restore(text, kept),
    do:
      Enum.reduce(kept, text, fn {marker, spelling}, acc ->
        String.replace(acc, marker, spelling)
      end)

  defp word(token) do
    cond do
      String.trim(token) == "" -> token
      leave?(token) -> token
      true -> capitalise(token)
    end
  end

  defp leave?(token) do
    letters = String.replace(token, ~r/[^\p{L}]/u, "")

    letters == "" or
      String.match?(token, ~r/^[\p{N}]/u) or
      String.match?(token, ~r/^\p{Co}/u) or
      all_caps?(letters) or
      inner_capital?(letters)
  end

  defp all_caps?(letters), do: String.length(letters) > 1 and letters == String.upcase(letters)

  defp inner_capital?(letters),
    do: letters |> String.slice(1..-1//1) |> then(&(&1 != String.downcase(&1)))

  # The first letter of each hyphenated part, after any opening bracket or quote.
  defp capitalise(token) do
    token
    |> then(&Regex.split(~r/-/, &1, include_captures: true))
    |> Enum.map_join(fn part ->
      case Regex.run(~r/^([^\p{L}\p{N}]*)(\p{L})(.*)$/su, part) do
        [_, lead, first, rest] -> lead <> String.upcase(first) <> rest
        _ -> part
      end
    end)
  end
end
