defmodule CantellaWeb.IssuesLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.AudioFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.{Artist, Release}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})

    # Folders the Naming Pattern wouldn't give: File names to fix.
    for {album, folder} <- [{"Blackjazz", "rips/bj"}, {"Grindstone", "rips/gs"}], n <- [1, 2] do
      audio_file!(Path.join([dir, folder, "track#{n}.flac"]),
        tags: %{
          artist: "Shining",
          album_artist: "Shining",
          album: album,
          date: "2010",
          title: "T#{n}",
          track: n
        },
        seconds: 0.1 * n
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{
      artist: Repo.get_by!(Artist, name: "Shining"),
      blackjazz: Repo.get_by!(Release, title: "Blackjazz")
    }
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "an Artist's Issues tab lists every Release with something to fix", %{
      conn: conn,
      artist: artist,
      blackjazz: blackjazz
    } do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}")
      refute has_element?(view, "#artist-issues-list-loading")

      view |> element("#artist-tab-issues") |> render_click()
      assert_patch(view, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)

      names = "#artist-issues-list-file_names"
      assert has_element?(view, names, "File names")
      assert has_element?(view, ~s(#{names} [data-release="#{blackjazz.id}"]), "Blackjazz")
      assert has_element?(view, "#{names} li[data-release]", "Grindstone")

      assert has_element?(
               view,
               ~s(#{names} a[href="/releases/#{blackjazz.id}?tab=files"]),
               "Blackjazz"
             )
    end

    test "a Release's Issues tab lists only its own, and its chips open it", %{
      conn: conn,
      blackjazz: blackjazz
    } do
      {:ok, view, _html} = live(conn, ~p"/releases/#{blackjazz.id}")
      assert has_element?(view, ~s(#chip-naming[href="/releases/#{blackjazz.id}?tab=issues"]))

      view |> element("#chip-naming") |> render_click()
      render_async(view)

      assert has_element?(view, "#release-issues-file_names", "File names")
      refute has_element?(view, "#release-issues li[data-release]", "Grindstone")
      assert has_element?(view, "#release-tab-issues", "2")
    end

    test "landing straight on the Issues tab looks for them", %{conn: conn, artist: artist} do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)
      assert has_element?(view, "#artist-issues-list-file_names")
    end
  end
end
