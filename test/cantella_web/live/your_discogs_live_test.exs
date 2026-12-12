defmodule CantellaWeb.YourDiscogsLiveTest do
  # The token is app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Ecto.Query, only: [from: 2]
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.{Release, Uncatalogued}
  alias Cantella.Discogs.Collection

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

    # The Blackjazz CD, linked from its tags.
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

    # One One One, by title only: never counts.
    audio_file!(Path.join([dir, "one", "1.flac"]),
      tags: %{
        artist: "Shining",
        album_artist: "Shining",
        album: "One One One",
        title: "I Won't Forget",
        track: 1
      },
      seconds: 1.3
    )

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    drain()
    :ok
  end

  defp drain, do: Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

  describe "as a Viewer" do
    setup :log_in_viewer

    test "without a username, is sent to Your settings", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/your-discogs")
      assert has_element?(page, "#nav-your-discogs")
      assert has_element?(page, "#your-discogs-none")
    end

    test "sees each item against the library, not ripped first", %{conn: conn, scope: scope} do
      :ok = Collection.set_username(scope, "drew")
      drain()

      {:ok, page, _html} = live(conn, ~p"/your-discogs")

      assert has_element?(page, "#your-discogs-2131338[data-status=edition]", "Ripped")
      assert has_element?(page, "#your-discogs-2131338", "×2")
      assert has_element?(page, "#your-discogs-2131338 a[href^='/releases/']", "Blackjazz")

      assert has_element?(
               page,
               "#your-discogs-2222222[data-status=album]",
               "You have another edition, not a rip of this one"
             )

      # A file of the Release lists the collection's copies of it, each
      # linking to its Discogs release.
      file =
        Repo.one!(
          from f in Cantella.Library.AudioFile, where: like(f.relative_path, "blackjazz/1%")
        )

      {:ok, facts, _html} = live(conn, ~p"/library/files/#{file.id}")
      assert has_element?(facts, "#web-your-discogs", "Your collection: Ripped")

      assert has_element?(
               facts,
               ~s(#web-your-discogs li a[href="https://www.discogs.com/release/2131338"])
             )

      # A download reads as the wantlist does; a title alone never matches.
      assert has_element?(page, "#your-discogs-3333333[data-status=none]", "Not in your library")

      assert ["your-discogs-3333333", "your-discogs-2222222", "your-discogs-2131338"] =
               page |> render() |> ids()

      page |> element("#your-discogs-status-none") |> render_click()
      assert has_element?(page, "#your-discogs-3333333")
      refute has_element?(page, "#your-discogs-2131338")

      page |> element("#your-discogs-status-all") |> render_click()
      page |> form("#your-discogs-folder", folder: "Shelf") |> render_change()
      assert has_element?(page, "#your-discogs-2222222")
      refute has_element?(page, "#your-discogs-3333333")

      page |> element("#your-discogs-tab-wantlist") |> render_click()
      assert has_element?(page, "#your-discogs-4444444", "Only the clear vinyl")
      assert has_element?(page, "#your-discogs-4444444", "Not in your library")
      refute has_element?(page, "#your-discogs-folder")
    end
  end

  describe "as an Editor with somewhere to download from" do
    setup :log_in_editor

    test "a wantlist item by an artist in the library can be wanted", %{conn: conn, scope: scope} do
      Cantella.AcquisitionFixtures.stub_acquisition()
      admin = Cantella.AccountsFixtures.scope_fixture(:admin)
      Cantella.AcquisitionFixtures.connect_prowlarr(admin)
      Cantella.AcquisitionFixtures.qbittorrent_fixture()

      :ok = Collection.set_username(scope, "drew")
      drain()

      {:ok, page, _html} = live(conn, ~p"/your-discogs?list=wantlist")
      page |> element("#want-4444444") |> render_click()

      assert %{source: "discogs", item_type: "release", item_id: "4444444", title: "Animal"} =
               Repo.one!(Cantella.Acquisition.Wanted)

      refute has_element?(page, "#want-4444444")
      assert has_element?(page, "#your-discogs-4444444", "Wanted")
    end
  end

  describe "as a Viewer, continued" do
    setup :log_in_viewer

    test "the same edition through a MusicBrainz link", %{conn: conn, scope: scope} do
      one = Repo.get_by!(Release, title: "One One One")

      Repo.insert!(%Cantella.ExternalLink{
        subject_type: "release",
        subject_id: one.id,
        source: "musicbrainz",
        external_id: Ecto.UUID.generate(),
        status: :linked,
        origin: :added,
        details: %{"discogs_release_id" => "3333333"}
      })

      :ok = Collection.set_username(scope, "drew")
      drain()

      {:ok, page, _html} = live(conn, ~p"/your-discogs")
      assert has_element?(page, "#your-discogs-3333333[data-status=edition]", "In your library")
    end

    test "meets the checklist and the Release page", %{conn: conn, scope: scope} do
      # A Blackjazz picture disc on the wantlist.
      stub_discogs(fn
        %Plug.Conn{request_path: "/users/drew/wants"} = conn ->
          Req.Test.json(conn, %{
            "pagination" => %{"pages" => 1},
            "wants" => [
              %{
                "id" => 9,
                "basic_information" => %{
                  "id" => 9,
                  "master_id" => 227_594,
                  "title" => "Blackjazz",
                  "formats" => [
                    %{"name" => "Vinyl", "qty" => "2", "descriptions" => ["Picture Disc"]}
                  ]
                }
              }
            ]
          })

        conn ->
          answer(conn)
      end)

      :ok = Collection.set_username(scope, "drew")
      drain()

      shining = Repo.get_by!(Cantella.Catalogue.Artist, name: "Shining")
      {:ok, artist, _html} = live(conn, ~p"/artists/#{shining.id}")

      assert has_element?(
               artist,
               ~s(#item-master-227594 .media-icons li[data-media="cd"])
             )

      assert has_element?(
               artist,
               ~s(#item-master-227594 .media-icons li[data-media="vinyl"])
             )

      refute has_element?(artist, "#item-master-227594-collection")

      assert has_element?(artist, "#item-master-227594-wantlist", "On your wantlist")

      blackjazz = Repo.get_by!(Release, title: "Blackjazz")
      {:ok, release, _html} = live(conn, ~p"/releases/#{blackjazz.id}")

      assert has_element?(release, ~s(.media-icons li[data-media="cd"]))
      refute has_element?(release, "#your-discogs-this-edition")
      assert has_element?(release, "#your-discogs-other-editions", "You also own this on Vinyl.")

      one = Repo.get_by!(Release, title: "One One One")
      {:ok, release, _html} = live(conn, ~p"/releases/#{one.id}")
      refute has_element?(release, "#your-discogs-note")
    end

    test "the Discography shows what's on your shelf, in colour, by how you own it", %{
      conn: conn,
      scope: scope
    } do
      # Blackjazz on CD (and as files), an Animal on tape only.
      stub_discogs(fn
        %Plug.Conn{request_path: "/users/drew/collection/folders/0/releases"} = conn ->
          Req.Test.json(conn, %{
            "pagination" => %{"page" => 1, "pages" => 1},
            "releases" => [
              %{
                "basic_information" => %{
                  "id" => 2_131_338,
                  "master_id" => 227_594,
                  "title" => "Blackjazz",
                  "formats" => [%{"name" => "CD", "qty" => "1"}]
                },
                "folder_id" => 1
              },
              %{
                "basic_information" => %{
                  "id" => 5011,
                  "master_id" => 501,
                  "title" => "Animal",
                  "formats" => [%{"name" => "Cassette", "qty" => "1"}]
                },
                "folder_id" => 1
              }
            ]
          })

        conn ->
          answer(conn)
      end)

      :ok = Collection.set_username(scope, "drew")
      drain()

      shining = Repo.get_by!(Cantella.Catalogue.Artist, name: "Shining")
      {:ok, artist, _html} = live(conn, ~p"/artists/#{shining.id}")

      # Not in the library, but on the shelf: in colour, with a tape.
      one = "#item-master-501[data-missing][data-collected]"
      assert has_element?(artist, one)
      assert has_element?(artist, ~s(#{one} .media-icons li[data-media="tape"]))
      refute has_element?(artist, "#{one} img.grayscale")

      # In the library and on CD.
      assert has_element?(
               artist,
               ~s(#item-master-227594[data-owned] .media-icons li[data-media="cd"])
             )

      # Counted as owned, said how.
      # Blackjazz and One One One as files, Animal on tape.
      assert has_element?(artist, "#discography-collected", "2 as files, 1 in your collection")
    end

    test "a version's own page: its details, tracks and your copies", %{conn: conn, scope: scope} do
      :ok = Collection.set_username(scope, "drew")
      drain()

      shining = Repo.get_by!(Cantella.Catalogue.Artist, name: "Shining")

      {:ok, page, _html} =
        live(conn, ~p"/artists/#{shining.id}/albums/master/227594/versions/discogs/2131338")

      assert has_element?(page, "#version-hero h1", "Blackjazz")

      assert has_element?(
               page,
               "#version-hero img[src='https://i.discogs.com/blackjazz-front.jpeg']"
             )

      assert has_element?(page, "#version-details", "Indie Recordings INDIE045CD")
      assert has_element?(page, "#version-details", "7 090014 381281")
      # Headings aren't tracks.
      assert has_element?(page, "#version-tracks li", "Exit Sun")
      refute has_element?(page, "#version-tracks li", "Bonus")
      assert has_element?(page, ~s(#version-hero .media-icons li[data-media="cd"]))
      refute has_element?(page, "#version-collected")
      assert has_element?(page, "#version-copies", "Shelf")

      assert has_element?(
               page,
               ~s(#source-discogs[data-linked][href="https://www.discogs.com/release/2131338"])
             )
    end

    test "an Uncatalogued Release never counts", %{conn: conn, scope: scope} do
      editor = Cantella.AccountsFixtures.scope_fixture(:editor)

      :ok =
        Uncatalogued.mark(editor, Repo.get_by!(Release, title: "Blackjazz").id, "custom_remaster")

      :ok = Collection.set_username(scope, "drew")
      drain()

      {:ok, page, _html} = live(conn, ~p"/your-discogs")
      assert has_element?(page, "#your-discogs-2131338[data-status=none]", "Not ripped")
      assert has_element?(page, "#your-discogs-2222222[data-status=none]")
    end
  end

  defp ids(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("#your-discogs-items li")
    |> LazyHTML.attribute("id")
  end
end
