defmodule Cantella.Catalogue.TitleClashTest do
  use ExUnit.Case, async: true

  alias Cantella.Catalogue.TitleClash

  test "reads the title out of a file name" do
    assert TitleClash.name_of("A/B/13 Ich Bin Ein Auslander (Die Krupps Mix).flac") ==
             "Ich Bin Ein Auslander (Die Krupps Mix)"

    assert TitleClash.name_of("A/01 01 Make Your Stash.flac") == "01 Make Your Stash"
    assert TitleClash.name_of("A/02-05 Home.flac") == "Home"
    assert TitleClash.name_of("A/track1.flac") == nil
    assert TitleClash.name_of("A/05 Audio Track 05.flac") == nil
    assert TitleClash.name_of("A/03 Track Of My Tears.flac") == "Track Of My Tears"
  end

  test "a title tag that names another song clashes" do
    assert TitleClash.clash?("C.P.I. #2", "Ich Bin Ein Auslander (Die Krupps Mix)")
    assert TitleClash.clash?("Wild West", "Kick To Kill ／ Let It Flow (Demo)")
  end

  test "characters a file name can't hold, accents and case do not clash" do
    refute TitleClash.clash?(
             "Ich Bin Ein Ausländer (Die Krupps mix)",
             "Ich Bin Ein Auslander (Die Krupps Mix)"
           )

    refute TitleClash.clash?(
             "Kick to Kill / Let It Flow (demo)",
             "Kick To Kill ／ Let It Flow (Demo)"
           )

    refute TitleClash.clash?("R.S.V.P.", "R.S.V.P.")
    refute TitleClash.clash?("Is It Me?", "Is It Me")
  end

  test "scene-style names, & for and, and small spelling differences do not clash" do
    refute TitleClash.clash?("01-Fix Me Up", "fix_me_up-fwyh")
    refute TitleClash.clash?("stars & stripes", "stars_and_stripes-radial")
    refute TitleClash.clash?("Familus Horribilus", "Familius Horribilus")

    refute TitleClash.clash?(
             "Can You Dig It? (Justin Strauss House mix)",
             "Can U Dig It? (Justin Strauss House Mix)"
           )

    assert TitleClash.clash?("Bulletproof! (7\" Adrian Sherwood mix)", "Karmadrome (remix)")
  end

  test "a name that only adds to the title is not a clash, and nothing to compare is not either" do
    refute TitleClash.clash?("Home", "Home (Live)")
    refute TitleClash.clash?("Make Your Stash", "01 Make Your Stash")
    refute TitleClash.clash?(nil, "Home")
    refute TitleClash.clash?("Home", nil)
  end
end
