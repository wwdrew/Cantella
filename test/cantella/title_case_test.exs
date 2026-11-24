defmodule Cantella.TitleCaseTest do
  use ExUnit.Case, async: true

  alias Cantella.TitleCase

  test "every word is capitalised, small ones too" do
    assert TitleCase.convert("Cowboys from Hell") == "Cowboys From Hell"
    assert TitleCase.convert("night of the living dead") == "Night Of The Living Dead"
    assert TitleCase.convert("a day in the life") == "A Day In The Life"
  end

  test "hyphens, brackets and quotes open a new word" do
    assert TitleCase.convert("self-titled (live at the fillmore)") ==
             "Self-Titled (Live At The Fillmore)"

    assert TitleCase.convert("\"heroes\" don't stop") == "\"Heroes\" Don't Stop"
  end

  test "words already in capitals, with a capital inside, or starting with a digit stay" do
    assert TitleCase.convert("MTV unplugged II") == "MTV Unplugged II"
    assert TitleCase.convert("mcCartney and the iPhone") == "mcCartney And The iPhone"
    assert TitleCase.convert("the 3rd and 1990s") == "The 3rd And 1990s"
    assert TitleCase.convert("AC/DC live") == "AC/DC Live"
  end

  test "a bracketed feat. is left as written" do
    assert TitleCase.convert("walk (feat. the band)") == "Walk (feat. the band)"
    assert TitleCase.convert("walk [ft. someone]") == "Walk [ft. someone]"
  end

  test "exceptions keep their spelling, as whole words only" do
    assert TitleCase.convert("songs for the k.d. lang fans", ["k.d. lang"]) ==
             "Songs For The k.d. lang Fans"

    assert TitleCase.convert("a band called of montreal", ["of montreal"]) ==
             "A Band Called of montreal"

    # What can't be told from a plain word is what the list is for.
    assert TitleCase.convert("deadmau5 live") == "Deadmau5 Live"
    assert TitleCase.convert("deadmau5 live", ["deadmau5"]) == "deadmau5 Live"

    # Not inside another word.
    assert TitleCase.convert("theory", ["the"]) == "Theory"
  end

  test "nothing and blank pass through" do
    assert TitleCase.convert(nil) == nil
    assert TitleCase.convert("") == ""
  end
end
