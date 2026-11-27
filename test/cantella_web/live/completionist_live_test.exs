defmodule CantellaWeb.CompletionistLiveTest do
  # The token is app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.Artist

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- [1, 2] do
      audio_file!(Path.join([dir, "blackjazz", "#{n}.flac"]),
        tags: %{
          artist: "Shining",
          album_artist: "Shining",
          album: "Blackjazz",
          discogs: "2131338",
          title: "T#{n}",
          track: n
        },
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

    %{shining: Repo.get_by!(Artist, name: "Shining")}
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "switches Completionist on in Your settings, and sees every edition", %{
      conn: conn,
      shining: shining
    } do
      {:ok, settings, _html} = live(conn, ~p"/settings/you")
      assert has_element?(settings, "#nav-your-settings")
      refute has_element?(settings, "#completionist-library[checked]")
      settings |> form("#completionist-form", on: "true") |> render_change()
      assert has_element?(settings, "#completionist-library[checked]")
      Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

      {:ok, page, _html} = live(conn, ~p"/artists/#{shining.id}")
      assert has_element?(page, "#edition-score-227594", "1 of 3 editions")
      assert has_element?(page, "#version-2131338[data-owned]", "Norway")
      assert has_element?(page, "#version-3308196", "Promo")

      page |> element("#version-3308196 button", "Not interested") |> render_click()
      assert has_element?(page, "#edition-score-227594", "1 of 2 editions")

      # The editions are counted beside the Discography's own score.
      assert has_element?(page, "#discography-editions", "editions")
    end

    test "is set from the artist's header and from the album's Release page", %{
      conn: conn,
      shining: shining
    } do
      release = Repo.one!(Cantella.Catalogue.Release)
      {:ok, plain, _html} = live(conn, ~p"/releases/#{release.id}")

      # Not tracking its editions, the title leads to the album in the Discography.
      assert has_element?(
               plain,
               ~s|#release-title[href^="/artists/#{shining.id}?tab=discography#item-master-"]|
             )

      {:ok, page, _html} = live(conn, ~p"/artists/#{shining.id}")
      assert has_element?(page, "#completionist-artist", "Completionist default (off)")
      page |> element("#completionist-artist-on") |> render_click()
      assert has_element?(page, "#completionist-artist", "Completionist on")

      {:ok, release_page, _html} = live(conn, ~p"/releases/#{release.id}")
      assert has_element?(release_page, "#release-hero #completionist-master", "default (off)")
      release_page |> element("#completionist-master-off") |> render_click()
      assert has_element?(release_page, "#release-hero #completionist-master", "off")
      refute has_element?(release_page, "#badge-completionist-editions")

      # Turning it on goes to the album itself: its tracks, then every edition.
      release_page |> element("#completionist-master-on") |> render_click()
      {path, _flash} = assert_redirect(release_page)
      assert path == ~p"/artists/#{shining.id}/albums/master/227594"
      Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

      {:ok, album, _html} = live(conn, path)
      assert has_element?(album, "#album-tracks")
      assert has_element?(album, "#edition-score-227594", "1 of 3 editions")
      assert has_element?(album, "#version-2131338[data-owned]")
      assert has_element?(album, "#version-3308196")

      # Each edition folds open on its own, and has a page of full details.
      assert has_element?(album, "#version-3308196 details summary", "Missing")
      assert has_element?(album, "#version-2131338 details summary", "Yours")

      assert has_element?(
               album,
               "#version-3308196 details a#version-3308196-page",
               "Full details"
             )

      # The Release's title leads there, and its Editions tab stays.
      {:ok, release_page, _html} = live(conn, ~p"/releases/#{release.id}")
      assert has_element?(release_page, ~s|#release-title[href="#{path}"]|)
      release_page |> element("#badge-completionist-editions") |> render_click()
      assert has_element?(release_page, "#release-panel-editions #version-3308196")

      # Turning it off leaves the Editions tab, which is gone, for the Release itself.
      release_page |> element("#completionist-master-off") |> render_click()
      assert_patch(release_page, ~p"/releases/#{release.id}")
      refute has_element?(release_page, "#release-tab-editions")

      # And turning it off on the album's own page returns to the Release.
      {:ok, release_page, _html} = live(conn, ~p"/releases/#{release.id}")
      release_page |> element("#completionist-master-on") |> render_click()
      {:ok, album, _html} = live(conn, path)
      album |> element("#completionist-master-off") |> render_click()
      assert_redirect(album, ~p"/releases/#{release.id}")
    end

    test "a browser's click also sends the button's own empty value", %{conn: conn} do
      release = Repo.one!(Cantella.Catalogue.Release)
      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")

      # A button's own `value` overrides a phx-value-value, so the choice has its own name.
      render_hook(page, "discogs-completionist", %{
        "level" => "master",
        "subject" => "227594",
        "value" => "",
        "choice" => "on"
      })

      # It took, and went to the album.
      assert_redirect(page)
    end

    test "turns it on for one album only", %{conn: conn, shining: shining} do
      {:ok, page, _html} = live(conn, ~p"/artists/#{shining.id}")
      refute has_element?(page, "#editions-227594")

      page |> element("#completionist-master-227594-on") |> render_click()
      Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

      assert has_element?(page, "#edition-score-227594", "1 of 3 editions")
      refute has_element?(page, "#editions-500")
    end
  end
end
