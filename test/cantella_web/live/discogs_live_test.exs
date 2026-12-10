defmodule CantellaWeb.DiscogsLiveTest do
  # The token is app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.{Artist, Release}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    album = fn folder, tags ->
      for {title, n} <- [{"One", 1}, {"Two", 2}] do
        audio_file!(Path.join([dir, folder, "#{n}.flac"]),
          tags: Map.merge(tags, %{title: title, track: n}),
          seconds: n / 10
        )
      end
    end

    album.("blackjazz", %{
      artist: "Shining",
      album_artist: "Shining",
      album: "Blackjazz",
      discogs: "2131338"
    })

    album.("low", %{artist: "David Bowie", album_artist: "David Bowie", album: "Low"})

    album.("cowboys", %{
      artist: "Pantera",
      album_artist: "Pantera",
      album: "Cowboys from Hell"
    })

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

    %{
      blackjazz: Repo.get_by!(Release, title: "Blackjazz"),
      bowie: Repo.get_by!(Artist, name: "David Bowie")
    }
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "a tag-linked Release shows its link, and unlinking leaves a note", %{
      conn: conn,
      blackjazz: blackjazz
    } do
      {:ok, page, _html} = live(conn, ~p"/releases/#{blackjazz.id}")
      assert has_element?(page, "#discogs-link a[href='https://www.discogs.com/release/2131338']")
      assert has_element?(page, "#discogs-link-origin", "From tags")

      page |> element("#discogs-unlink") |> render_click()
      refute has_element?(page, "#discogs-link")

      assert has_element?(
               page,
               "#discogs-unlinked-note",
               "Your tags say Discogs release 2131338; you unlinked it."
             )

      {:ok, artist, _html} = live(conn, ~p"/artists/#{blackjazz.artist_id}")
      assert has_element?(artist, "#discogs-link", "Shining (2) on Discogs")
    end

    test "chooses each Artist's Candidate in turn on one page, from Needs attention", %{
      conn: conn
    } do
      {:ok, artists, _html} = live(conn, ~p"/artists")
      assert has_element?(artists, "#link-to-discogs", "Match 2 artists to Discogs")

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)

      assert has_element?(
               overview,
               "#attention-discogs-candidates",
               "Candidates wait for you to choose: David Bowie, Pantera."
             )

      {:ok, page, _html} =
        overview
        |> element("#attention-discogs-candidates a")
        |> render_click()
        |> follow_redirect(conn, ~p"/artists/discogs")

      bowie = "#discogs-artist-#{Repo.get_by!(Artist, name: "David Bowie").id}"
      pantera = "#discogs-artist-#{Repo.get_by!(Artist, name: "Pantera").id}"
      assert has_element?(page, pantera)

      # Each artist starts folded, with what Discogs found in its header.
      assert has_element?(page, "#discogs-candidates-help", "Yes, this is them")
      assert has_element?(page, "#{bowie}-toggle", "1 possible match")
      refute has_element?(page, "#{bowie} li")
      page |> element("#{bowie}-toggle") |> render_click()
      assert has_element?(page, "#{bowie} li", "1 of your 1 Release")
      assert has_element?(page, "#{bowie} [data-match]", "% match")
      page |> element("#{bowie} li button", "Yes, this is them") |> render_click()
      refute has_element?(page, bowie)
      assert has_element?(page, pantera)

      page |> element("#{pantera}-toggle") |> render_click()
      page |> element("#{pantera}-picker-dismiss") |> render_click()
      assert has_element?(page, "#discogs-candidates-empty")

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      refute has_element?(overview, "#attention-discogs-candidates")

      {:ok, artist, _html} =
        live(conn, ~p"/artists/#{Repo.get_by!(Artist, name: "David Bowie").id}")

      assert has_element?(artist, "#discogs-link-origin", "Confirmed by")
    end

    test "searches again, and pastes a link", %{conn: conn, bowie: bowie} do
      {:ok, page, _html} = live(conn, ~p"/artists/#{bowie.id}")

      page |> form("#discogs-candidates-search-form", query: "Nobody At All") |> render_submit()
      assert has_element?(page, "#discogs-candidates-searching")
      Oban.drain_queue(queue: :discogs, with_safety: false)

      assert has_element?(
               page,
               "#discogs-candidates-none",
               ~s(Discogs found nothing for "Nobody At All")
             )

      page |> form("#discogs-candidates-add-form", url: "not a link") |> render_submit()
      assert render(page) =~ "That isn&#39;t a Discogs artist link."

      page
      |> form("#discogs-candidates-add-form",
        url: "https://www.discogs.com/artist/10263-David-Bowie"
      )
      |> render_submit()

      Oban.drain_queue(queue: :discogs, with_safety: false)
      assert has_element?(page, "#discogs-link", "David Bowie on Discogs")
      assert has_element?(page, "#discogs-link-origin", "Added by")
    end

    test "an unlinked Artist shows up again when searched again, marked", %{
      conn: conn,
      blackjazz: blackjazz
    } do
      {:ok, page, _html} = live(conn, ~p"/artists/#{blackjazz.artist_id}")
      page |> element("#discogs-unlink") |> render_click()
      page |> form("#discogs-candidates-search-form", query: "Shining") |> render_submit()
      Oban.drain_queue(queue: :discogs, with_safety: false)

      assert has_element?(page, "#discogs-candidates li:last-child", "Shining (2)")
      assert has_element?(page, "#discogs-candidates li:last-child", "You unlinked this before.")

      page
      |> element("#discogs-candidates li:last-child button", "Yes, this is them")
      |> render_click()

      assert has_element?(page, "#discogs-link", "Shining (2) on Discogs")
    end

    test "can't open Integrations", %{conn: conn} do
      assert {:error, {:redirect, _}} = live(conn, ~p"/settings/integrations")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "sees links, but no Candidates or buttons", %{
      conn: conn,
      blackjazz: blackjazz,
      bowie: bowie
    } do
      {:ok, page, _html} = live(conn, ~p"/releases/#{blackjazz.id}")
      assert has_element?(page, "#discogs-link")
      refute has_element?(page, "#discogs-unlink")

      {:ok, page, _html} = live(conn, ~p"/artists/#{bowie.id}")
      refute has_element?(page, "#discogs-candidates")
    end
  end

  describe "as an Admin" do
    setup :log_in_admin

    test "Integrations shows the connection", %{conn: conn} do
      Cantella.Discogs.connect()
      Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

      {:ok, page, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(page, "#discogs-status[data-status=connected]", "Connected as drew")
      assert has_element?(page, "#discogs-queued", "0")
      assert has_element?(page, "#discogs-linked", "1 Artist, 1 Release")
      assert has_element?(page, "#nav-integrations")

      Application.delete_env(:cantella, :discogs_token)
      {:ok, page, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(page, "#discogs-status[data-status=not-configured]", "DISCOGS_TOKEN")
    end

    test "a refused token shows in Needs attention", %{conn: conn} do
      stub_discogs(fn conn -> Plug.Conn.send_resp(conn, 401, "{}") end)
      Cantella.Discogs.connect()
      Oban.drain_queue(queue: :discogs, with_safety: false, with_limit: 1)

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-discogs-failing", "Discogs connection failing")

      {:ok, metadata, _html} = live(conn, ~p"/metadata")
      assert has_element?(metadata, "#metadata-connections #attention-discogs-failing")

      {:ok, page, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(page, "#discogs-status[data-status=refused]")
    end
  end

  test "Editors don't hear about the connection", %{conn: conn} do
    stub_discogs(fn conn -> Plug.Conn.send_resp(conn, 401, "{}") end)
    Cantella.Discogs.connect()
    Oban.drain_queue(queue: :discogs, with_safety: false, with_limit: 1)

    {:ok, overview, _html} = live(log_in_user(conn, user_fixture(:editor)), ~p"/")
    render_async(overview, 5_000)
    refute has_element?(overview, "#attention-discogs-failing")
  end
end
