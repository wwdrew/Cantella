defmodule CantellaWeb.Catalogue.AlbumLinkLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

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
end
