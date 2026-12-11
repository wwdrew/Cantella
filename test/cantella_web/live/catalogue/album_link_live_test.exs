defmodule CantellaWeb.Catalogue.AlbumLinkLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.MusicBrainzFixtures, only: [connect_musicbrainz: 0]

  alias Cantella.{ExternalLink, MusicBrainz, Repo}
  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.Editions.{Candidate, Search}

  setup :log_in_editor

  defp release! do
    artist = Repo.insert!(%Artist{name: "Shining", name_key: "shining"})

    Repo.insert!(%Release{
      title: "Animal",
      artist_id: artist.id,
      grouping_key: "k|animal|#{System.unique_integer([:positive])}"
    })
  end

  defp candidate!(search, id, group, album, position) do
    Repo.insert!(%Candidate{
      search_id: search.id,
      external_id: id,
      title: album,
      agrees: ["recordings"],
      position: position,
      album: %{
        "album" => album,
        "album_artist" => "Shining",
        "original_date" => "2018",
        "release_group_mbid" => group
      }
    })
  end

  test "shows the album it's linked to, and says the edition isn't known", %{conn: conn} do
    release = release!()

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz_album",
      external_id: "g1",
      name: "Animal",
      status: :linked,
      origin: :matched,
      details: %{"facts" => %{"album" => "Animal"}}
    })

    {:ok, view, _} = live(conn, ~p"/releases/#{release.id}?tab=sources")
    assert has_element?(view, "#musicbrainz-album-link", "not which edition")

    view |> element("#musicbrainz-album-unlink") |> render_click()
    refute has_element?(view, "#musicbrainz-album-link")
    assert MusicBrainz.Albums.linked(release.id) == nil
  end

  test "asks which album when the editions are on more than one", %{conn: conn} do
    release = release!()

    search =
      Repo.insert!(%Search{release_id: release.id, source: "musicbrainz", outcome: :waiting})

    candidate!(search, "e1", "g-album", "Animal", 0)
    candidate!(search, "e2", "g-comp", "Animal (Deluxe)", 1)

    {:ok, view, _} = live(conn, ~p"/releases/#{release.id}")
    assert has_element?(view, "#next-steps #album-choice", "Which album is this?")

    view |> element("#album-choice-g-album button", "This album") |> render_click()

    assert %ExternalLink{external_id: "g-album", origin: :confirmed} =
             MusicBrainz.Albums.linked(release.id)

    refute has_element?(view, "#album-choice")
  end

  test "editions that fit nothing don't make albums of their own, and a lone album is offered",
       %{conn: conn} do
    release = release!()

    search =
      Repo.insert!(%Search{release_id: release.id, source: "musicbrainz", outcome: :waiting})

    candidate!(search, "e1", "g-album", "Animal", 0)

    # A cassette and a regional pressing of something else, agreeing with nothing.
    for {id, group} <- [{"c1", "g-tape"}, {"c2", "g-taiwan"}] do
      Repo.insert!(%Candidate{
        search_id: search.id,
        external_id: id,
        title: "Animal",
        formats: ["Cassette"],
        disagrees: ["tracks", "media", "country"],
        position: 1,
        album: %{"album" => "Animal", "release_group_mbid" => group}
      })
    end

    {:ok, view, _} = live(conn, ~p"/releases/#{release.id}")
    assert has_element?(view, "#next-steps #album-choice", "Is this the album?")
    assert has_element?(view, "#album-choice-g-album")
    refute has_element?(view, "#album-choice-g-tape")
    refute has_element?(view, "#album-choice-g-taiwan")
  end

  test "Look again asks MusicBrainz again, from the album's own place", %{conn: conn} do
    connect_musicbrainz()
    release = release!()

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz_album",
      external_id: "g1",
      name: "Animal",
      status: :linked,
      origin: :matched,
      details: %{"facts" => %{"album" => "Animal"}}
    })

    {:ok, view, _} = live(conn, ~p"/releases/#{release.id}?tab=sources")
    view |> element("#musicbrainz-album-look-again") |> render_click()

    assert %Search{outcome: :waiting, searched_at: nil} =
             Repo.get_by(Search, release_id: release.id, source: "musicbrainz")
  end

  test "says so when no edition is likely, instead of listing them to pick", %{conn: conn} do
    connect_musicbrainz()
    release = release!()

    search =
      Repo.insert!(%Search{
        release_id: release.id,
        source: "musicbrainz",
        outcome: :waiting,
        searched_at: DateTime.utc_now(:second)
      })

    Repo.insert!(%Candidate{
      search_id: search.id,
      external_id: "t1",
      title: "Animal",
      formats: ["Cassette"],
      disagrees: ["tracks", "media"],
      position: 0,
      album: %{}
    })

    {:ok, view, _} = live(conn, ~p"/releases/#{release.id}?tab=sources")
    assert has_element?(view, "#musicbrainz-edition-unlikely", "hasn't matched one")
    assert has_element?(view, "#musicbrainz-edition-more", "1 unlikely")
  end

  test "shows the Discogs master it's linked to, and unlinks it", %{conn: conn} do
    release = release!()

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "discogs_master",
      external_id: "500",
      name: "Animal",
      status: :linked,
      origin: :matched,
      details: %{"facts" => %{"album" => "Animal"}}
    })

    {:ok, view, _} = live(conn, ~p"/releases/#{release.id}?tab=sources")
    assert has_element?(view, "#discogs-master-link", "not which edition")
    assert has_element?(view, "#discogs-master-link", "track list")

    view |> element("#discogs-master-unlink") |> render_click()
    refute has_element?(view, "#discogs-master-link")
    assert Cantella.Discogs.Masters.linked(release.id) == nil
  end

  test "a release whose album is known isn't asked about its edition, and the rest can be searched again",
       %{conn: conn} do
    known = release!()

    unknown =
      Repo.insert!(%Release{
        title: "Hole",
        artist_id: known.artist_id,
        grouping_key: "k|hole|#{System.unique_integer([:positive])}"
      })

    for r <- [known, unknown] do
      Repo.insert!(%Search{
        release_id: r.id,
        source: "discogs",
        outcome: :waiting,
        searched_at: DateTime.utc_now(:second)
      })
    end

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: known.id,
      source: "discogs_master",
      external_id: "500",
      name: "Animal",
      status: :linked,
      origin: :matched,
      details: %{"facts" => %{"album" => "Animal"}}
    })

    {:ok, view, _} = live(conn, ~p"/releases/discogs")
    # Only the release whose album isn't known is asked about.
    assert has_element?(view, "#discogs-artist-#{known.artist_id}", "1 release to check")

    view |> element("#discogs-look-again-all") |> render_click()

    assert [%{args: %{"release_id" => id}}] =
             Repo.all(Oban.Job) |> Enum.filter(&(&1.args["task"] == "match_edition"))

    assert id == unknown.id
  end
end
