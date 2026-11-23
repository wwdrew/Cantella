defmodule Cantella.Conversion.TagsTest do
  use ExUnit.Case, async: true

  alias Cantella.Conversion.Tags
  alias Cantella.Library.AudioFile

  defp flac(tags), do: %AudioFile{format: :flac, tags: tags}

  test "a valid ISRC is carried to an AAC Copy and not listed as left out" do
    original = flac(%{"TITLE" => ["T1"], "ISRC" => ["NOX001000001"]})

    assert %{set: %{"----:com.apple.iTunes:ISRC" => ["NOX001000001"]}} =
             Tags.for_copy(original, "mp4", false)

    assert Tags.not_carried(original, "mp4", false) == []
  end

  test "a value the tag writer can't read is named as not carried, not dropped silently" do
    original =
      flac(%{
        "TITLE" => ["T1"],
        "ISRC" => ["NOX0010001"],
        "MUSICBRAINZ_ALBUMID" => ["not-a-uuid"]
      })

    %{set: set} = Tags.for_copy(original, "mp4", false)
    refute Map.has_key?(set, "----:com.apple.iTunes:ISRC")

    assert Enum.sort(Tags.not_carried(original, "mp4", false)) ==
             ["ISRC", "MUSICBRAINZ_ALBUMID"]
  end

  test "between Vorbis comments every tag is copied as it is, so nothing is left out" do
    original = flac(%{"ISRC" => ["NOX0010001"]})

    assert %{set: %{"ISRC" => ["NOX0010001"]}} = Tags.for_copy(original, "vorbis", true)
    assert Tags.not_carried(original, "vorbis", true) == []
  end
end
