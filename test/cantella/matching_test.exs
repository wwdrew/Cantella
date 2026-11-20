defmodule Cantella.MatchingTest do
  use ExUnit.Case, async: true

  alias Cantella.Matching

  test "preferred releases put forced ids first and rank by recording count" do
    files = [
      %{"releases" => ["a", "b"]},
      %{"releases" => ["b", "b"]},
      %{"releases" => ["c"]}
    ]

    assert Matching.preferred_releases(files, ["c"]) == ["c", "b", "a"]
  end

  test "assign prefers recording id, then disc and track tags" do
    tracks =
      Matching.tracks(%{
        "artist-credit" => [%{"name" => "Shining", "artist" => %{"name" => "Shining"}}],
        "media" => [
          %{
            "position" => 1,
            "tracks" => [
              %{
                "position" => 1,
                "title" => "One",
                "recording" => %{"id" => "rec-1", "length" => 1000}
              },
              %{
                "position" => 2,
                "title" => "Two",
                "recording" => %{"id" => "rec-2", "length" => 2000}
              }
            ]
          }
        ]
      })

    files = [
      %{"recording_id" => "rec-2", "tags" => %{}, "duration_ms" => 2000, "path" => "2.flac"},
      %{
        "recording_id" => nil,
        "tags" => %{"track" => 1, "disc" => 1},
        "duration_ms" => 1000,
        "path" => "1.flac"
      }
    ]

    assigned = Matching.assign(tracks, files)

    assert [
             %{"title" => "One", "file" => 1, "by_sound" => false},
             %{"title" => "Two", "file" => 0, "by_sound" => true}
           ] = assigned
  end
end
