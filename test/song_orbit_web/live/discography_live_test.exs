defmodule SongOrbitWeb.DiscographyLiveTest do
  # The token is app-wide config, so these run apart from async tests.
  use SongOrbitWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import SongOrbit.AudioFixtures
  import SongOrbit.DiscogsFixtures

  alias SongOrbit.{Library, Repo}
  alias SongOrbit.Catalogue.{Artist, Release}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    admin = SongOrbit.AccountsFixtures.scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for {folder, album, extra} <- [
          {"blackjazz", "Blackjazz", %{discogs: "2131338"}},
          {"animal", "Animal", %{}}
        ],
        n <- [1, 2] do
      audio_file!(Path.join([dir, folder, "#{n}.flac"]),
        tags:
          %{artist: "Shining", album_artist: "Shining", album: album, title: "T#{n}", track: n}
          |> Map.merge(extra),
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

  describe "as an Editor" do
    setup :log_in_editor

    test "shows owned and missing items, matches a Release, and refreshes", %{
      conn: conn,
      shining: shining
    } do
      {:ok, artists, _html} = live(conn, ~p"/artists")
      assert has_element?(artists, "#score-#{shining.id}", "1 of 7 on Discogs")

      {:ok, page, _html} = live(conn, ~p"/artists/#{shining.id}")
      assert has_element?(page, "#discography-score", "1 of 7")
      assert has_element?(page, "#discography-album #item-master-227594[data-owned]", "Blackjazz")

      assert has_element?(
               page,
               "#discography-album #item-master-500[data-missing]",
               "One One One"
             )

      assert has_element?(page, "#discography-live", "Live Blackjazz")
      refute has_element?(page, "#discography", "Live In Oslo")
      refute has_element?(page, "#artist-releases")

      # Two Animals on Discogs, so it waits for an Editor.
      animal = Repo.get_by!(Release, title: "Animal")
      assert has_element?(page, "#unmatched-#{animal.id}")

      page
      |> form("#unmatched-#{animal.id} form", item: "master:502")
      |> render_submit()

      refute has_element?(page, "#discography-unmatched")
      assert has_element?(page, "#item-master-502[data-owned]")
      assert has_element?(page, "#discography-score", "2 of 7")

      page |> element("#discography-refresh") |> render_click()
      assert has_element?(page, "#discography-refreshing")
      Oban.drain_queue(queue: :discogs, with_safety: false)
      refute has_element?(page, "#discography-refreshing")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "marks items Not interested for themselves, but can't match or refresh", %{
      conn: conn,
      shining: shining
    } do
      {:ok, page, _html} = live(conn, ~p"/artists/#{shining.id}")
      refute has_element?(page, "#discography-refresh")
      refute has_element?(page, "#discography-unmatched form")

      page
      |> element("#item-release-21578791 button", "Not interested")
      |> render_click()

      assert has_element?(page, "#item-release-21578791", "Not interested")
      assert has_element?(page, "#discography-score", "1 of 6")

      page |> element("#item-release-21578791 button", "Undo") |> render_click()
      assert has_element?(page, "#discography-score", "1 of 7")
    end
  end
end
