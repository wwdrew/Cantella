defmodule Cantella.Catalogue.Names do
  @moduledoc false
  # Shared name comparison for cataloguing and callers.

  @doc "How names are compared: Unicode-normalised, lower case, single spaces."
  def key(nil), do: ""

  def key(text) do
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

  defp catalog_paren?(inner),
    do: String.match?(inner, ~r/\d/) and not String.match?(inner, @title_paren)
end
