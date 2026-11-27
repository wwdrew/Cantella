defmodule CantellaWeb.AddArtistLiveTest do
  # MusicBrainz's contact is app-wide config.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.AcquisitionFixtures

  alias Cantella.Repo
  alias Cantella.Catalogue.Artist

  setup :log_in_editor

  test "find an artist, add them, and land on their page", %{conn: conn} do
    Cantella.MusicBrainzFixtures.connect_musicbrainz()

    Req.Test.stub(Cantella.MusicBrainz.Client, fn conn ->
      Req.Test.json(conn, %{
        "artists" => [
          %{
            "id" => "1e0b4bbb-cd52-41df-9fea-a3a56af0e2b5",
            "name" => "Leprous",
            "country" => "NO"
          }
        ]
      })
    end)

    {:ok, artists, _html} = live(conn, ~p"/artists")
    assert has_element?(artists, "#artists-add-artist", "Add Artist")
    {:ok, wanted, _html} = live(conn, ~p"/wanted")
    refute has_element?(wanted, "#add-artist")

    {:ok, view, _html} = live(conn, ~p"/artists/add")
    view |> form("#add-artist-search", %{name: "Leprous"}) |> render_submit()
    render_async(view)

    assert has_element?(view, "#found-musicbrainz", "Leprous")
    assert has_element?(view, "#found-discogs", "isn't connected")

    view |> form("#add-artist-mode", %{mode: "future"}) |> render_change()

    {:ok, page, _html} =
      view
      |> element("#found-musicbrainz-1e0b4bbb-cd52-41df-9fea-a3a56af0e2b5 button", "Add")
      |> render_click()
      |> follow_redirect(conn)

    leprous = Repo.get_by!(Artist, name: "Leprous")
    assert render(page) =~ "Added Leprous"
    assert Repo.get!(Cantella.Acquisition.ArtistSetting, leprous.id).wanted_mode == "future"
    assert has_element?(page, "#remove-artist")
  end

  test "a free search of the indexers", %{conn: conn} do
    stub_acquisition()
    connect_prowlarr(Cantella.AccountsFixtures.scope_fixture(:admin))
    sabnzbd_fixture()

    {:ok, downloads, _html} = live(conn, ~p"/downloads")
    assert has_element?(downloads, "#free-search")

    {:ok, view, _html} = live(conn, ~p"/downloads/search?#{%{q: "Shining Blackjazz"}}")
    render_async(view)

    assert has_element?(view, "#result-0", "Shining-Blackjazz-FLAC-2010")
    view |> element("#grab-0") |> render_click()
    render_async(view)

    assert %{artist_id: nil, target_title: nil, protocol: "usenet"} =
             Repo.one!(Cantella.Acquisition.Download)
  end
end
