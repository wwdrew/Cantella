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

    test "turns it on for one album only", %{conn: conn, shining: shining} do
      {:ok, page, _html} = live(conn, ~p"/artists/#{shining.id}")
      refute has_element?(page, "#editions-227594")

      page |> form("#completionist-master-227594", value: "on") |> render_change()
      Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

      assert has_element?(page, "#edition-score-227594", "1 of 3 editions")
      refute has_element?(page, "#editions-500")
    end
  end
end
