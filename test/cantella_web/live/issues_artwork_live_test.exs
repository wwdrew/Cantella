defmodule CantellaWeb.IssuesArtworkLiveTest do
  # MusicBrainz's contact is app-wide config.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.AudioFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.{Artist, Release}

  @moduletag :tmp_dir

  @ours "11111111-0000-4000-8000-000000000001"

  setup %{tmp_dir: dir} do
    connect_musicbrainz()

    art = Path.join(dir, ".art")
    ours = File.read!(image!(Path.join(art, "ours.png"), "testsrc", 1200))
    apple = File.read!(image!(Path.join(art, "apple.png"), "mandelbrot", 1600))

    stub_musicbrainz(fn conn ->
      Req.Test.json(conn, %{
        "releases" => [%{"id" => @ours, "barcode" => "7041888512321", "date" => "2010"}]
      })
    end)

    Req.Test.stub(Cantella.Deezer.Client, &Req.Test.json(&1, %{"data" => []}))

    Req.Test.stub(Cantella.Artwork.Client, fn conn ->
      case {conn.host, conn.request_path} do
        {"itunes.apple.com", "/search"} ->
          Req.Test.json(conn, %{
            "results" => [
              %{
                "artistName" => "Shining",
                "collectionName" => "Blackjazz",
                "artworkUrl100" => "https://is1.mzstatic.com/image/a/100x100bb.jpg"
              }
            ]
          })

        {_, "/image/a/3000x3000bb.jpg"} ->
          Plug.Conn.send_resp(conn, 200, apple)

        {_, "/release/" <> @ours <> "/front"} ->
          Plug.Conn.send_resp(conn, 200, ours)

        _ ->
          Plug.Conn.send_resp(conn, 404, "")
      end
    end)

    # No artwork anywhere: a problem for Issues.
    audio_file!(Path.join([dir, "music", "Shining", "Blackjazz", "01 T1.flac"]),
      tags: %{
        artist: "Shining",
        album_artist: "Shining",
        album: "Blackjazz",
        title: "T1",
        track: 1,
        BARCODE: "7041888512321"
      }
    )

    admin = Cantella.AccountsFixtures.scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{name: "Music", path: Path.join(dir, "music")})

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    release = Repo.get_by!(Release, title: "Blackjazz")
    Cantella.Artwork.check(release.id)

    %{artist: Repo.get_by!(Artist, name: "Shining"), release: release}
  end

  test "covers are served at full size, to people signed in only", %{conn: conn, tmp_dir: dir} do
    image = File.read!(image!(Path.join([dir, ".art", "full.png"]), "testsrc", 2000))
    sha = Cantella.Artwork.Store.put(image)

    assert conn |> get(~p"/artwork/original/#{sha}") |> redirected_to() =~ "/login"

    conn = log_in_user(conn, Cantella.AccountsFixtures.user_fixture(:viewer))
    full = get(conn, ~p"/artwork/original/#{sha}")
    assert full.status == 200
    assert hd(get_resp_header(full, "content-type")) =~ "image/png"
    assert byte_size(full.resp_body) == byte_size(image)

    # Not kept at full size: its cover-art copy instead.
    missing = String.duplicate("a", 64)
    assert get(conn, ~p"/artwork/original/#{missing}") |> redirected_to() == "/artwork/#{missing}"
    assert get(conn, "/artwork/original/nope").status == 404
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "a Release's cover is found, chosen, zoomed and written from its card", %{
      conn: conn,
      artist: artist,
      release: release,
      tmp_dir: dir
    } do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)

      card = "#artist-issues-list-#{release.id}"
      assert has_element?(view, "#{card}-artwork", "artwork problems")

      view |> element("#{card}-artwork-toggle") |> render_click()
      cover = "#{card}-cover"
      render_async(view)

      # Both are offered; the best is this edition's, not the store's bigger one.
      assert has_element?(view, ~s(#{cover} [data-tier="edition"]), "1200×1200")
      assert has_element?(view, ~s(#{cover} [data-tier="store"]), "1600×1600")
      view |> element("#best-cover") |> render_click()
      assert has_element?(view, ~s(#{cover} [data-tier="edition"][data-picked="true"]))
      assert has_element?(view, ~s(#{cover} [data-tier="store"][data-picked="false"]))

      # Any opens full screen, to compare with what's there and step through.
      view
      |> element(~s(#{cover} [data-tier="store"] button[title="View large and compare"]))
      |> render_click()

      viewer = "#{cover}-viewer"
      assert has_element?(view, "#{viewer}-caption", "2 of 2 · 1600×1600")
      assert has_element?(view, ~s(#{viewer}-image[src^="/artwork/original/"]))

      view |> element("#{viewer}-mode-side") |> render_click()
      assert has_element?(view, ~s(#{viewer}[data-mode="side"]), "No cover yet")

      view |> element("#{viewer}-mode-swipe") |> render_click()
      assert has_element?(view, "#{viewer}-swipe [data-swipe-range]")

      view |> element("#{viewer}-next") |> render_click()
      assert has_element?(view, "#{viewer}-caption", "1 of 2 · 1200×1200")
      assert has_element?(view, "#{viewer}", "Chosen")

      # Choosing in the viewer chooses for the card.
      view |> element("#{viewer}-prev") |> render_click()
      view |> element("#{viewer}-use-both") |> render_click()
      assert has_element?(view, ~s(#{cover} [data-tier="store"][data-picked="true"]))

      view |> element("#{viewer}-close") |> render_click()
      refute has_element?(view, viewer)

      view |> element("#best-cover") |> render_click()
      view |> element("#preview-cover") |> render_click()
      assert has_element?(view, "#tag-preview")
      view |> element("#write-tags") |> render_click()
      assert has_element?(view, "#{card}-artwork-busy", "Writing the cover…")

      Oban.drain_queue(queue: :tags)
      folder = Path.join([dir, "music", "Shining", "Blackjazz"])
      assert Enum.any?(File.ls!(folder), &String.starts_with?(&1, "cover."))
    end

    test "what was chosen and previewed while still searching stays", %{
      conn: conn,
      artist: artist
    } do
      release = Repo.get_by!(Release, artist_id: artist.id)
      # Something to pick before the next search has found anything.
      Cantella.Artwork.Search.run(release.id)
      test = self()

      # Deezer answers only when told to, so the search is still running.
      Req.Test.stub(Cantella.Deezer.Client, fn conn ->
        send(test, {:searching, self()})

        receive do
          :answer -> Req.Test.json(conn, %{"data" => []})
        after
          5_000 -> Req.Test.json(conn, %{"data" => []})
        end
      end)

      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)
      card = "#artist-issues-list-#{release.id}"
      view |> element("#{card}-artwork-toggle") |> render_click()
      assert_receive {:searching, search}, 5_000

      view |> element("#best-cover") |> render_click()
      view |> element("#preview-cover") |> render_click()
      assert has_element?(view, "#tag-preview")

      send(search, :answer)
      render_async(view, 5_000)
      refute has_element?(view, "#{card}-cover-searching")
      assert has_element?(view, "#tag-preview")
    end
  end
end
