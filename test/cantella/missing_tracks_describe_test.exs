defmodule Cantella.Catalogue.MissingTracksDescribeTest do
  use ExUnit.Case, async: true

  alias Cantella.Catalogue.MissingTracks

  defp track(disc, number, title), do: %{disc: disc, number: number, title: title}

  test "a whole disc is named as a disc, not counted as a track" do
    disc = track(19, nil, "All 20 tracks of disc 19 (A, B, C…)")
    assert {"Disc 19 (all 20 tracks)", false} = MissingTracks.describe([disc])
  end

  test "tracks are counted" do
    assert {"1 track", false} = MissingTracks.describe([track(1, 3, "Three")])

    assert {"2 tracks", true} =
             MissingTracks.describe([track(1, 3, "Three"), track(1, 4, "Four")])
  end

  test "discs and tracks together" do
    missing = [track(19, nil, "All 20 tracks of disc 19"), track(2, 5, "Five")]
    assert {"Disc 19 (all 20 tracks) and 1 track", true} = MissingTracks.describe(missing)
  end
end
