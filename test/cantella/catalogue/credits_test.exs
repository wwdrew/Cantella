defmodule Cantella.Catalogue.CreditsTest do
  use ExUnit.Case, async: true

  alias Cantella.Catalogue.Credits

  test "curly and straight apostrophes are the same name" do
    assert Credits.loose("Jane’s Addiction") == Credits.loose("Jane's Addiction")
    assert Credits.loose("Ned’s Atomic Dustbin") == Credits.loose("ned's atomic dustbin")
  end

  test "typographic dashes match a hyphen, and a leading The is set aside" do
    assert Credits.loose("Shangri‐La") == Credits.loose("Shangri-La")
    assert Credits.loose("The Dandy Warhols") == Credits.loose("Dandy Warhols")
  end

  test "different artists stay different" do
    refute Credits.loose("KMFDM feat. PIG") == Credits.loose("KMFDM")
  end
end
