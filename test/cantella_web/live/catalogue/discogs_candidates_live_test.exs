defmodule CantellaWeb.Catalogue.DiscogsCandidatesLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Cantella.Catalogue.{Artist, ArtistSplit, ArtistSplitMember, Recording, Release, Track}
  alias Cantella.Discogs.{Candidate, Search}
  alias Cantella.Repo

  setup :log_in_editor

  test "an artist with no albums shows the tracks they're credited on", %{conn: conn} do
    various = Repo.insert!(%Artist{name: "Various Artists", name_key: "various artists"})
    credit = "Billy Bragg, Andy White & Sinéad O’Connor"
    credited = Repo.insert!(%Artist{name: credit, name_key: String.downcase(credit)})
    andy = Repo.insert!(%Artist{name: "Andy White", name_key: "andy white"})

    release =
      Repo.insert!(%Release{
        title: "Peace Together",
        grouping_key: "peace together",
        artist_id: various.id
      })

    recording = Repo.insert!(%Recording{title: "Religious Persuasion"})

    Repo.insert!(%Track{
      release_id: release.id,
      recording_id: recording.id,
      artist_id: credited.id,
      title: "Religious Persuasion",
      disc_number: 1,
      track_number: 7,
      position_key: "1-7"
    })

    Repo.insert!(%ArtistSplit{artist_id: credited.id, status: :split, source: "tags", parts: []})
    Repo.insert!(%ArtistSplitMember{split_id: credited.id, member_id: andy.id, position: 1})

    search =
      Repo.insert!(%Search{
        artist_id: andy.id,
        query: "Andy White",
        searched_at: DateTime.utc_now()
      })

    Repo.insert!(%Candidate{
      search_id: search.id,
      discogs_id: "1",
      name: "Andy White (4)",
      profile: "Singer-songwriter from Belfast.",
      position: 1
    })

    {:ok, view, _} = live(conn, ~p"/artists/discogs")

    assert has_element?(view, "#discogs-artist-#{andy.id}", "on 1 track of yours")

    view |> element("#discogs-artist-#{andy.id}-toggle") |> render_click()

    assert has_element?(
             view,
             "#discogs-artist-#{andy.id}-picker-appears-on",
             "Religious Persuasion"
           )

    assert has_element?(view, "#discogs-artist-#{andy.id}-picker-appears-on", "Peace Together")
    assert has_element?(view, "#discogs-artist-#{andy.id}-picker-appears-on", "Sinéad")
  end
end
