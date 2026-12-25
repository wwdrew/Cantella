defmodule Cantella.Catalogue.Names do
  @moduledoc false
  # Shared name comparison for cataloguing and callers.

  @doc "How names are compared: Unicode-normalised, lower case, single spaces."
  def key(nil), do: ""

  def key(text) do
    if plain?(text), do: String.downcase(text, :ascii), else: full_key(text)
  end

  # Most names are printable ASCII with single spaces between words, already
  # as `full_key/1` would leave them but for their case. Checking is far
  # cheaper than doing the Unicode work, over tens of thousands of titles.
  defp plain?(<<?\s, _::binary>>), do: false
  defp plain?(text), do: plain_rest?(text)

  defp plain_rest?(<<>>), do: true
  defp plain_rest?(<<?\s>>), do: false
  defp plain_rest?(<<?\s, ?\s, _::binary>>), do: false
  defp plain_rest?(<<c, rest::binary>>) when c in 0x20..0x7E, do: plain_rest?(rest)
  defp plain_rest?(_), do: false

  defp full_key(text) do
    text
    |> String.normalize(:nfc)
    |> String.downcase()
    |> String.split()
    |> Enum.join(" ")
  end

  # Words that mean a trailing parenthetical is part of the title, not a
  # catalogue number. "(Live)" and "(2024 Remaster)" stay; "(INFECT 10CD)" peels.
  @title_paren ~r/\b(remaster(?:ed)?|remix(?:ed)?|edition|version|demo|live|deluxe|expanded|anniversary|bonus|volume|vol\.?|part|disc|side|explicit|clean|mono|stereo)\b/iu

  @doc """
  Album title with a trailing catalogue-number parenthetical removed.
  "(INFECT 10CD)" peels; "(Live)" and "(2024 Remaster)" stay.
  """
  def peel_album(nil), do: nil
  def peel_album(title), do: elem(peel_catalog(title), 0)

  @doc """
  `{album, catalog_number}` when the title ends in a catalogue-number
  parenthetical; otherwise `{title, nil}`.
  """
  def peel_catalog(nil), do: {nil, nil}

  def peel_catalog(title) do
    title = String.trim(title)

    case Regex.run(~r/^(.*?)\s*\(([^)]+)\)\s*$/u, title) do
      [_, base, inner] ->
        base = String.trim(base)
        inner = String.trim(inner)

        if base != "" and catalog_paren?(inner),
          do: {base, inner},
          else: {title, nil}

      _ ->
        {title, nil}
    end
  end

  # A year (1824, 2009, 1970-1980) dates the title; it's never a catno.
  @year ~r/(?<![\d])(1[5-9]|20)\d{2}(?![\d])/u

  # "(CD1)", "(Disc 2)": which disc of the set this is, not a catalogue number.
  @disc_paren ~r/\A(cd|dvd|disc|disk)\s*\d{1,2}\z/iu

  # Digits alone ("3", "45") are a volume or a number in the title;
  # all-digit catnos ("4509-91190-2") are long.
  defp catalog_paren?(inner) do
    digits = inner |> String.replace(~r/\D/u, "") |> String.length()
    letters? = String.match?(inner, ~r/\p{L}/u)

    digits > 0 and (letters? or digits >= 5) and
      not String.match?(inner, @title_paren) and
      not String.match?(inner, @disc_paren) and
      not (String.match?(inner, @year) and not String.match?(inner, ~r/\d{5}/u))
  end
end
