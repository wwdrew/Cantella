defmodule CantellaWeb.ReleaseGroupsLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for {folder, tags} <- [
          {"blackjazz-cd",
           %{
             "album" => "Blackjazz",
             "date" => "2010",
             "DISCOGS_MASTER_RELEASE_ID" => "227594",
             "CATALOG #" => "INDIE045CD",
             "LABEL" => "Indie Recordings",
             "MEDIA" => "CD"
           }},
          {"blackjazz-web",
           %{
             "album" => "Blackjazz",
             "date" => "2024",
             "DISCOGS_MASTER_RELEASE_ID" => "227594",
             "MEDIA" => "Digital Media"
           }},
          {"animal-single", %{"album" => "Animal", "date" => "2018"}},
          {"animal-album", %{"album" => "Animal", "date" => "2019"}},
          {"live-blackjazz",
           %{
             "album" => "Live Blackjazz",
             "date" => "2011",
             "DISCOGS_MASTER_RELEASE_ID" => "503",
             "MUSICBRAINZ_RELEASEGROUPID" => "6b0e8c5a-4b0e-4a8e-9a43-6c8e2f8f1a02"
           }},
          {"hwp",
           %{
             "album" => "Blackjazz Live at the Heavy Water Plant",
             "date" => "2024",
             "DISCOGS_MASTER_RELEASE_ID" => "503",
             "MUSICBRAINZ_RELEASEGROUPID" => "6b0e8c5a-4b0e-4a8e-9a43-6c8e2f8f1a03"
           }}
        ] do
      audio_file!(Path.join([dir, folder, "1.flac"]),
        tags:
          Map.merge(tags, %{
            "artist" => "Shining",
            "album_artist" => "Shining",
            "title" => "One",
            "track" => "1"
          }),
        seconds: 0.1
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{
      cd: Repo.get_by!(Release, title: "Blackjazz", year: 2010),
      web: Repo.get_by!(Release, title: "Blackjazz", year: 2024)
    }
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "grids show one cover per Release Group; several editions open the album overview", %{
      conn: conn,
      cd: cd,
      web: web
    } do
      {:ok, page, _html} = live(conn, ~p"/releases")
      group = "#group-#{cd.release_group_id}"
      assert has_element?(page, "#{group}[data-editions='2']", "2 editions")
      assert has_element?(page, ~s(#{group}[href="/albums/#{cd.release_group_id}"]))
      refute has_element?(page, "#group-#{Repo.get_by!(Release, year: 2018).release_group_id}")

      {:ok, album, _html} = live(conn, ~p"/albums/#{cd.release_group_id}")
      render_async(album)
      assert has_element?(album, "#album-hero", "Blackjazz")

      assert has_element?(
               album,
               "#album-edition-#{cd.id}",
               "2010 · CD · Indie Recordings INDIE045CD"
             )

      assert has_element?(album, "#album-edition-#{web.id}", "2024 · Digital Media")

      # One held edition goes straight to that Release.
      alone = Repo.get_by!(Release, year: 2018)

      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, ~p"/albums/#{alone.release_group_id}")

      assert to == ~p"/releases/#{alone.id}"

      {:ok, artist, _html} = live(conn, ~p"/artists/#{cd.artist_id}")
      assert has_element?(artist, "#artist-releases #{group}[data-editions='2']")
    end

    test "a Release shows its Edition details and other editions, and can be split out", %{
      conn: conn,
      cd: cd,
      web: web
    } do
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      assert has_element?(page, "#edition-catalog_number", "INDIE045CD")
      assert has_element?(page, "#edition-label", "Indie Recordings")
      assert has_element?(page, "#other-editions #other-edition-#{web.id}", "2024")

      {:ok, web_page, _html} = live(conn, ~p"/releases/#{web.id}")
      web_page |> element("#not-same-album") |> render_click()
      refute has_element?(web_page, "#other-editions")

      assert has_element?(
               web_page,
               "#grouping-disagreement-#{cd.id}",
               "You said this isn't the same album as Blackjazz"
             )

      # The other page follows along.
      refute has_element?(page, "#other-editions")

      web_page
      |> element("#grouping-disagreement-#{cd.id} button", "Follow the tags")
      |> render_click()

      assert has_element?(web_page, "#other-editions #other-edition-#{cd.id}")
    end

    test "Same album as… groups two Releases by hand", %{conn: conn} do
      single = Repo.get_by!(Release, title: "Animal", year: 2018)
      album = Repo.get_by!(Release, title: "Animal", year: 2019)

      {:ok, page, _html} = live(conn, ~p"/releases/#{single.id}")
      refute has_element?(page, "#other-editions")
      page |> form("#same-album-form", other: album.id) |> render_submit()
      assert has_element?(page, "#other-editions #other-edition-#{album.id}")
    end

    test "tags that disagree wait in Needs attention", %{conn: conn} do
      live_blackjazz = Repo.get_by!(Release, title: "Live Blackjazz")
      hwp = Repo.get_by!(Release, year: 2024, title: "Blackjazz Live at the Heavy Water Plant")

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-grouping", "Live Blackjazz")

      {:ok, page, _html} =
        overview
        |> element("#attention-grouping a")
        |> render_click()
        |> follow_redirect(conn)

      other =
        if page |> render() =~ "grouping-disagreement-#{hwp.id}", do: hwp, else: live_blackjazz

      page
      |> element("#grouping-disagreement-#{other.id} button", "Same album")
      |> render_click()

      assert has_element?(page, "#other-editions #other-edition-#{other.id}")

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      refute has_element?(overview, "#attention-grouping")
    end

    test "the Release editor edits Edition details", %{conn: conn, cd: cd} do
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}?panel=edit")
      assert has_element?(page, "#release-catalog_number[value='INDIE045CD']")
      assert has_element?(page, "#release-barcode")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "sees other editions, but can't change them or hear of disagreements", %{
      conn: conn,
      cd: cd
    } do
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      assert has_element?(page, "#other-editions")
      refute has_element?(page, "#not-same-album")
      refute has_element?(page, "#same-album-form")

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      refute has_element?(overview, "#attention-grouping")
    end
  end
end
