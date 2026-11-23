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

end
