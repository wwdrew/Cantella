defmodule Cantella.Catalogue.NamesTest do
  use ExUnit.Case, async: true

  alias Cantella.Catalogue.Names

  test "peel_catalog lifts a trailing catalogue number out of the album title" do
    assert Names.peel_catalog("Dos Dedos Mis Amigos (INFECT 10CD)") ==
             {"Dos Dedos Mis Amigos", "INFECT 10CD"}

    assert Names.peel_catalog("Dos Dedos Mis Amigos (INFECT/LIB D31352)") ==
             {"Dos Dedos Mis Amigos", "INFECT/LIB D31352"}

    assert Names.peel_album("Dos Dedos Mis Amigos") == "Dos Dedos Mis Amigos"
  end

  test "peel_catalog keeps title parentheticals that are not catalogue numbers" do
    assert Names.peel_catalog("Blackjazz (Live)") == {"Blackjazz (Live)", nil}
    assert Names.peel_catalog("Grindstone (2024 Remaster)") == {"Grindstone (2024 Remaster)", nil}
    assert Names.peel_catalog("Animal (Deluxe Edition)") == {"Animal (Deluxe Edition)", nil}
  end

  test "peel_catalog keeps disc markers: (CD1) says which disc, not which pressing" do
    for title <- ["Making Your Thoughts Work For You (CD1)", "Mystery (Disc 2)", "Box (DVD 3)"] do
      assert Names.peel_catalog(title) == {title, nil}
    end

    # A real catalogue number that starts with CD is still one.
    assert Names.peel_catalog("W.F.O. (CD 82630)") == {"W.F.O.", "CD 82630"}
  end

  test "peel_catalog keeps years, year ranges and small numbers in the title" do
    for title <- [
          "Revolver (2009)",
          "Hits (1970-1980)",
          "Symphony No. 9 (1824)",
          "OK Computer (OKNOTOK 1997 2017)",
          "Peter Gabriel (3)"
        ] do
      assert Names.peel_catalog(title) == {title, nil}
    end
  end

  test "peel_catalog still lifts catalogue numbers that are only digits" do
    assert Names.peel_catalog("Wish (4509-91190-2)") == {"Wish", "4509-91190-2"}
    assert Names.peel_catalog("One Word (MDCP-4044)") == {"One Word", "MDCP-4044"}
  end

  # What `key/1` has always meant, spelled out.
  defp expected(text),
    do: text |> String.normalize(:nfc) |> String.downcase() |> String.split() |> Enum.join(" ")

  test "key is lower case with single spaces" do
    assert Names.key("Ritual de lo Habitual") == "ritual de lo habitual"
    assert Names.key("  Two   Spaces ") == "two spaces"
    assert Names.key("Tab\tand\nnewline") == "tab and newline"
    assert Names.key("") == ""
    assert Names.key(nil) == ""
  end

  test "composed and decomposed accents compare equal" do
    assert Names.key("Bjo\u0308rk") == Names.key("Björk")
    assert Names.key("BJÖRK") == "björk"
  end

  test "the shortcut for plain text answers as the full comparison does" do
    pieces = [
      "a",
      "Z",
      "1",
      " ",
      "  ",
      "\t",
      "\n",
      ".",
      "(",
      "é",
      "e\u0301",
      "İ",
      "\u00A0",
      <<0x1F>>
    ]

    :rand.seed(:exsss, {1, 2, 3})

    for _ <- 1..5_000 do
      text = Enum.map_join(1..:rand.uniform(8), fn _ -> Enum.random(pieces) end)
      assert Names.key(text) == expected(text), inspect(text)
    end
  end

  test "Discogs names compare without their number or punctuation" do
    assert Cantella.Discogs.name_key("Shining (2)") == "shining"
    assert Cantella.Discogs.name_key("Day...This") == "day this"
    assert Cantella.Discogs.name_key("Day… This") == "day this"
    assert Cantella.Discogs.name_key("Guns N' Roses") == "guns n roses"
    assert Cantella.Discogs.name_key("Revolver (Live)") == "revolver live"
  end
end
