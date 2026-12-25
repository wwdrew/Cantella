defmodule Cantella.AttentionTest do
  use Cantella.DataCase, async: true

  alias Cantella.Attention

  # What the dashboard hands over once its checks are in: nothing waiting.
  defp found(overrides \\ %{}) do
    none = %{count: 0}

    Map.merge(
      %{
        overview: %{
          missing: 0,
          unreadable: 0,
          no_snapshot: 0,
          audio_changed: 0,
          damaged_audio: 0,
          possible_moves: 0,
          duplicates: 0,
          misplaced: 0,
          not_in_album: 0
        },
        tagging: %{unwritten: none, ready: none, conflicts: none},
        discogs: %{candidates: none, editions: none, conflicts: none, failing: false},
        musicbrainz: %{editions: none, conflicts: none, failing: false},
        locked: none,
        renames: none,
        scan_problems: 0,
        grouping: [],
        suggestions: %{values: [], grouping: []},
        acoustid: %{doubtful: none, failing: false},
        lastfm: %{refused: false},
        tidal: %{refused: false},
        apple_music: %{refused: false},
        artwork: none,
        copies: 0,
        rips: %{count: 0, mismatches: 0, disagreements: 0, unread: 0},
        replaygain: %{missing: [], outdated: []},
        waiting_downloads: [],
        backup: nil,
        upgrades: [],
        recycle_waiting: [],
        missing_tracks: 0,
        matches: %{},
        box_suggestions: 0,
        duplicate_artists: []
      },
      overrides
    )
  end

  test "with nothing waiting there is nothing to look at" do
    assert Attention.total(found()) == 0
    assert Attention.levels(found()) == %{wrong: 0, differs: 0, note: 0}
  end

  test "every row is counted under its own level" do
    found =
      found(%{
        matches: %{error: 3, warning: 2},
        missing_tracks: 4,
        replaygain: %{missing: [1, 2], outdated: []}
      })

    assert Attention.total(found) == 3 + 2 + 4 + 2
    # Wrong matches are wrong; a warning on a match and missing tracks differ;
    # ReplayGain is only a note.
    assert Attention.levels(found) == %{wrong: 3, differs: 6, note: 2}
  end

  test "a failing connection is one wrong thing, however many things it affects" do
    found =
      found(%{
        discogs: %{
          candidates: %{count: 0},
          editions: %{count: 0},
          conflicts: %{count: 0},
          failing: true
        }
      })

    assert {"discogs-failing", 1} in Attention.counts(found)
    assert Attention.levels(found).wrong == 1
  end

  test "every counted row has a level of its own" do
    for {id, _count} <- Attention.counts(found()) do
      assert Cantella.Severity.of_id(id) in Cantella.Severity.levels()
    end
  end
end
