defmodule SongOrbitWeb.SuggestedValuesLiveTest do
  # The token is app-wide config, so these run apart from async tests.
  use SongOrbitWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures
  import SongOrbit.DiscogsFixtures

  alias SongOrbit.{Library, Repo}
  alias SongOrbit.Catalogue.Release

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

    shining = %{"artist" => "Shining", "album_artist" => "Shining"}

    for {folder, tags} <- [
          {"blackjazz-cd",
           Map.merge(shining, %{
             "album" => "Blackjazz",
             "date" => "2010",
             "DISCOGS" => "2131338",
             "RELEASECOUNTRY" => "SE"
           })},
          {"blackjazz-web",
           Map.merge(shining, %{
             "album" => "Blackjazz",
             "date" => "2024",
             "DISCOGS_RELEASE_ID" => "30010"
           })}
        ],
        n <- [1, 2] do
      audio_file!(Path.join([dir, folder, "#{n}.flac"]),
        tags: Map.merge(tags, %{"title" => "T#{n}", "track" => "#{n}"}),
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

    %{
      cd: Repo.get_by!(Release, title: "Blackjazz", year: 2010),
      web: Repo.get_by!(Release, title: "Blackjazz", year: 2024)
    }
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "a Release's gaps are ticked, previewed and written", %{conn: conn, cd: cd} do
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      assert has_element?(page, "#suggested-label[data-kind=gap]", "Indie Recordings")
      assert has_element?(page, "#suggested-label input[checked]")
      assert has_element?(page, "#suggested-country[data-kind=differs]", "Discogs says")
      refute has_element?(page, "#suggested-country input[checked]")

      {:ok, editor, _html} =
        page
        |> form("#suggested-form", use: ["label", "discogs_master_id"])
        |> render_submit()
        |> follow_redirect(conn)

      assert has_element?(editor, "#tag-preview", "Indie Recordings")
      assert has_element?(editor, "#tag-preview", "227594")
      editor |> element("#write-tags") |> render_click()
      Oban.drain_queue(queue: :tags)

      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      refute has_element?(page, "#suggested-label")
      assert has_element?(page, "#edition-label", "Indie Recordings")
    end

    test "Keep mine, and grouping, from Needs attention", %{conn: conn, cd: cd, web: web} do
      {:ok, overview, _html} = live(conn, ~p"/")
      assert has_element?(overview, "#attention-suggested-values", "1 pair to group")

      {:ok, page, _html} =
        overview
        |> element("#attention-suggested-values a")
        |> render_click()
        |> follow_redirect(conn, ~p"/releases/suggestions")

      [a, b] = Enum.sort([cd.id, web.id])
      pair = "#grouping-suggestion-#{a}-#{b}"
      page |> element("#{pair} button", "Group them") |> render_click()
      refute has_element?(page, pair)

      page
      |> element("#suggested-#{cd.id}-country button", "Keep mine")
      |> render_click()

      refute has_element?(page, "#suggested-#{cd.id}-country")
      assert has_element?(page, "#suggested-#{cd.id}-label")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "sees no suggestions", %{conn: conn, cd: cd} do
      assert {:error, {:redirect, _}} = live(conn, ~p"/releases/suggestions")
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      refute has_element?(page, "#suggested")
    end
  end
end
