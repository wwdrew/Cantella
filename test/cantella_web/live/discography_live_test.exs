defmodule CantellaWeb.DiscographyLiveTest do
  # The token is app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.{Artist, Release}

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
      # Studio albums: Blackjazz held, of One One One, Animal and it. The grid
      # shows that as the ring round the portrait; the list says it in words.
      {:ok, grid, _html} = live(conn, ~p"/artists")
      refute has_element?(grid, "#score-#{shining.id}")

      {:ok, artists, _html} = live(conn, ~p"/artists?view=list")
      assert has_element?(artists, "#score-#{shining.id}", "1 of 3 studio albums")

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
      # Your own albums are under their own tab, beside the Discography.
      assert has_element?(page, "#artist-albums #artist-releases")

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

  describe "Manual search (#119)" do
    setup :log_in_editor

    test "is offered on what's missing once Acquisition is set up", %{
      conn: conn,
      shining: shining
    } do
      {:ok, page, _html} = live(conn, ~p"/artists/#{shining.id}")
      refute has_element?(page, "#search-master-500")

      Cantella.AcquisitionFixtures.stub_acquisition()

      Cantella.AcquisitionFixtures.connect_prowlarr(
        Cantella.AccountsFixtures.scope_fixture(:admin)
      )

      Cantella.AcquisitionFixtures.qbittorrent_fixture()

      {:ok, page, _html} = live(conn, ~p"/artists/#{shining.id}")
      refute has_element?(page, "#item-master-227594 a", "Manual search")

      assert page
             |> element("#search-master-500")
             |> render_click()
             |> follow_redirect(conn)
             |> elem(2) =~ "every music indexer"
    end
  end

  describe "Wanted (#121)" do
    setup :log_in_editor

    setup do
      Cantella.AcquisitionFixtures.stub_acquisition()

      Cantella.AcquisitionFixtures.connect_prowlarr(
        Cantella.AccountsFixtures.scope_fixture(:admin)
      )

      Cantella.AcquisitionFixtures.qbittorrent_fixture()
      :ok
    end

    test "Want an album, see it on the Wanted page, and unwant it", %{
      conn: conn,
      shining: shining,
      user: user
    } do
      {:ok, page, _html} = live(conn, ~p"/artists/#{shining.id}")

      page |> element("#want-master-500") |> render_click()
      assert has_element?(page, "#want-master-500[data-wanted]", "Wanted")

      wanted = Repo.one!(Cantella.Acquisition.Wanted)
      assert {wanted.title, wanted.item_id, wanted.added_by_id} == {"One One One", "500", user.id}

      {:ok, wanted_page, _html} = live(conn, ~p"/wanted")
      assert has_element?(wanted_page, "#wanted-#{wanted.id}", "One One One")
      assert has_element?(wanted_page, "#wanted-#{wanted.id} .wanted-result", "Not searched yet")

      wanted_page |> element("#wanted-#{wanted.id} button", "Unwant") |> render_click()
      assert has_element?(wanted_page, "#wanted-empty")
    end

    test "every missing album of the kinds counted is Wanted for an artist", %{
      conn: conn,
      shining: shining
    } do
      {:ok, page, _html} = live(conn, ~p"/artists/#{shining.id}")

      page
      |> form("#artist-acquisition")
      |> render_change(%{"acquisition" => %{"wanted_mode" => "all"}})

      titles = Repo.all(Cantella.Acquisition.Wanted) |> Enum.map(& &1.title) |> Enum.sort()
      assert "One One One" in titles
      # Albums and EPs only: not the live album, and not what's owned.
      refute "Live Blackjazz" in titles
      refute "Blackjazz" in titles
      assert has_element?(page, "#want-master-500[data-wanted]")
    end

    test "select albums and Want, skip or stop wanting them together", %{
      conn: conn,
      shining: shining
    } do
      {:ok, page, _html} = live(conn, ~p"/artists/#{shining.id}")
      refute has_element?(page, "#select-master-500")
      refute has_element?(page, "#discography-selection")

      page |> element("#discography-select") |> render_click()
      page |> element("#select-master-500") |> render_click()
      assert has_element?(page, "#discography-selection", "1 selected")

      page |> element("#bulk-want") |> render_click()
      assert has_element?(page, "#want-master-500[data-wanted]")
      refute has_element?(page, "#discography-selection")

      page |> element("#select-master-500") |> render_click()
      page |> element("#bulk-unwant") |> render_click()
      refute has_element?(page, "#want-master-500[data-wanted]")

      page |> element("#select-master-500") |> render_click()
      page |> element("#bulk-skip") |> render_click()
      assert has_element?(page, "#item-master-500", "Not interested")
    end
  end
end
