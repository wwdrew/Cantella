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
      render_async(view)

      # This edition's cover is chosen over the store's bigger one.
      assert has_element?(
               view,
               ~s(#{card}-art [data-tier="edition"][data-picked="true"]),
               "1200×1200"
             )

      assert has_element?(
               view,
               ~s(#{card}-art [data-tier="store"][data-picked="false"]),
               "1600×1600"
             )

      assert has_element?(view, "#{card}-art", "1 folder image, embedded in 1 file")

      # Any can be zoomed, or chosen instead.
      store = element(view, ~s(#{card}-art [data-tier="store"] button[title="Zoom"]))
      render_click(store)
      assert has_element?(view, "#{card}-art-zoom")

      view |> element("#{card}-art-write") |> render_click()
      assert has_element?(view, "#{card}-artwork-busy", "Writing the cover…")

      Oban.drain_queue(queue: :tags)
      folder = Path.join([dir, "music", "Shining", "Blackjazz"])
      assert Enum.any?(File.ls!(folder), &String.starts_with?(&1, "cover."))
    end
  end
end
