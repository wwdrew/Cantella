defmodule Cantella.Catalogue.TagFieldsTest do
  use ExUnit.Case, async: true

  alias Cantella.Catalogue.TagFields

  defp extract(key, value), do: TagFields.extract(%{key => [value]})

  test "each format's name for a field is read, whatever its capitals" do
    for key <- ["TITLE", "title", "TIT2", "©nam"] do
      assert extract(key, " Song ").title == "Song"
    end
  end

  test "a blank value falls through to the next name for the field" do
    assert TagFields.extract(%{"TITLE" => ["  "], "TIT2" => ["Song"]}).title == "Song"
  end

  test "track and disc numbers, with and without totals" do
    assert %{track_number: 3, track_total: 12} = extract("TRCK", "3/12")
    assert %{track_number: 3, track_total: nil} = extract("TRACKNUMBER", "03")
    assert %{track_number: nil, disc_number: 1} = extract("TRACKNUMBER", "0")
    assert %{disc_number: 2, disc_total: 2} = extract("TPOS", "2/2")
  end

  test "dates are put in one form, and give a year" do
    for date <- ["1973-03-01", "1973.03.01", "1973/03/01", "1973-03-01T00:00:00"] do
      assert %{date: "1973-03-01", year: 1973} = extract("DATE", date)
    end

    assert %{date: "1973-3-1", year: 1973} = extract("DATE", "1973-3-1")
    assert %{date: "March 1973", year: 1973} = extract("DATE", "March 1973")
    assert %{date: "soon", year: nil} = extract("DATE", "soon")
  end

  test "placeholders say nothing, but names that start like them do" do
    for empty <- ["none", "[None]", "N/A", "na", "unknown", "[ unknown ]", "-", "---"] do
      assert extract("LABEL", empty).label == nil, empty
    end

    for name <- ["Nonesuch", "Unknown Pleasures Records", "-ismist", "[PIAS]"] do
      assert extract("LABEL", name).label == name
    end
  end

  test "identifiers must look like identifiers" do
    id = "f27ec8db-af05-4f36-916e-3d57f91ecf5e"

    assert extract("MUSICBRAINZ_ALBUMID", String.upcase(id)).release_mbid == id
    assert extract("MUSICBRAINZ_ALBUMID", id <> "x").release_mbid == nil
    assert extract("ISRC", "GB-AYE-06-01498").isrc == "GBAYE0601498"
    assert extract("ISRC", "nope").isrc == nil
  end

  test "a Discogs release is read from its own tag or a link in a URL tag" do
    link = "https://www.discogs.com/release/123-Name"

    assert extract("DISCOGS_RELEASE_ID", "000123").discogs_release_id == "123"

    for key <- ["WOAR", "WXXX:discogs", "URL_DISCOGS_RELEASE_SITE"] do
      assert extract(key, link).discogs_release_id == "123", key
    end

    for key <- ["Notes_Discogs", "COMMENT", "WAAAA"] do
      assert extract(key, link).discogs_release_id == nil, key
    end
  end

  test "several genres and release types are all kept" do
    assert TagFields.extract(%{"GENRE" => ["Rock", "Pop; Folk"]}).genre == ["Rock", "Pop", "Folk"]
    assert TagFields.extract(%{"RELEASETYPE" => ["album", "live"]}).release_type == "album; live"
    assert TagFields.extract(%{}).genre == []
  end
end
