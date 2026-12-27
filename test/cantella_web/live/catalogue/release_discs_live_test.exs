defmodule CantellaWeb.Catalogue.ReleaseDiscsLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Cantella.Catalogue.{Artist, Recording, Release, Track}
  alias Cantella.Library.{AudioFile, StorageRoot}
  alias Cantella.{ExternalLink, Repo}

  setup :log_in_editor

  # Def FX's Baptism: two discs in one folder; MusicBrainz lists both
  # numbers and the second disc's name, but not which number is which.
  defp baptism!(opts \\ []) do
    root = Repo.insert!(%StorageRoot{name: "Music", path: "/music"})
    artist = Repo.insert!(%Artist{name: "Def FX", name_key: "def fx"})

    release =
      Repo.insert!(%Release{
        title: "Baptism",
        grouping_key: "baptism",
        artist_id: artist.id,
        catalog_number: "PHCD-29X"
      })

    for {disc, count} <- [{1, 3}, {2, 2}], n <- 1..count do
      recording = Repo.insert!(%Recording{title: "Track #{disc}-#{n}"})

      track =
        Repo.insert!(%Track{
          release_id: release.id,
          recording_id: recording.id,
          title: "Track #{disc}-#{n}",
          disc_number: disc,
          track_number: n,
          position_key: "#{disc}-#{n}"
        })

      Repo.insert!(%AudioFile{
        storage_root_id: root.id,
        relative_path: "Def FX/Baptism (PHCD-29X)/0#{disc} 0#{n}.flac",
        format: :flac,
        codec: "flac",
        size: 1,
        mtime: ~U[2026-01-01 00:00:00Z],
        last_seen_at: DateTime.utc_now(),
        track_id: track.id,
        tags: Keyword.get(opts, :tags, %{}) |> Map.merge(%{"DISCNUMBER" => ["#{disc}"]})
      })
    end

    numbers = Keyword.get(opts, :numbers, ["PHCD-29", "PHCD-29X"])

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz",
      external_id: Ecto.UUID.generate(),
      name: "Baptism",
      status: :linked,
      origin: :tags,
      details: %{
        "facts" => %{
          "catalog_number" => hd(numbers),
          "catalog_numbers" => numbers,
          "discs" => [
            %{"position" => 1, "format" => "CD", "tracks" => 3},
            %{"position" => 2, "title" => "Live at Small Planet", "format" => "CD", "tracks" => 2}
          ]
        }
      }
    })

    release
  end

  test "an album page shows each disc, flags the guess, and confirms it", %{conn: conn} do
    r = baptism!()
    {:ok, view, _} = live(conn, ~p"/releases/#{r.id}")

    assert has_element?(view, "#discs-verify")
    assert has_element?(view, "#disc-row-1-suggested", "To check")
    assert has_element?(view, "#state-disc_numbers")
    assert has_element?(view, ~s(input[name="discs[2][title]"][value="Live at Small Planet"]))
    assert has_element?(view, ~s(input[name="discs[1][catalog_number]"][value="PHCD-29"]))

    view
    |> form("#disc-details-form", %{
      "discs" => %{
        "1" => %{"title" => "", "catalog_number" => "PHCD-29"},
        "2" => %{"title" => "Live at Small Planet", "catalog_number" => "PHCD-29X"}
      }
    })
    |> render_submit()

    refute has_element?(view, "#discs-verify")
    refute has_element?(view, "#state-disc_numbers")
    assert has_element?(view, "#discs-preview")

    view |> element("#discs-preview") |> render_click()
    # The test's folder isn't a real one, so nothing here can be written.
    assert has_element?(view, "#discs-write-preview", "5 files can't be written")
  end
end
