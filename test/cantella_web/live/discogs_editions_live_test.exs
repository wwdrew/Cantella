defmodule CantellaWeb.DiscogsEditionsLiveTest do
  # The token is app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.Release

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
          {"hwp",
           Map.merge(shining, %{
             "album" => "Blackjazz Live at the Heavy Water Plant",
             "date" => "2024",
             "BARCODE" => "3617387955389"
           })},
          {"grindstone",
           Map.merge(shining, %{
             "album" => "Grindstone",
             "date" => "2007",
             "CATALOGNUMBER" => "RCD2066"
           })},
          {"animal", Map.merge(shining, %{"album" => "Animal", "date" => "2018"})}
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
    :ok
  end

  defp release(title), do: Repo.get_by!(Release, title: title)

  describe "as an Editor" do
    setup :log_in_editor

    test "works through every doubtful edition on one page, from Needs attention", %{conn: conn} do
      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-discogs-editions", "Animal, Grindstone")

      {:ok, page, _html} =
        overview
        |> element("#attention-discogs-editions a")
        |> render_click()
        |> follow_redirect(conn, ~p"/releases/discogs")

      grindstone = "#discogs-edition-#{release("Grindstone").id}"
      animal = "#discogs-edition-#{release("Animal").id}"
      shining = "#discogs-artist-#{release("Animal").artist_id}"

      # The page says what to do, and starts with the artist folded.
      assert has_element?(page, "#discogs-help", "None of these are right")
      assert has_element?(page, shining, "Shining")
      assert has_element?(page, shining, "2 releases to check")
      refute has_element?(page, grindstone)

      page |> element("#{shining}-toggle") |> render_click()

      assert has_element?(
               page,
               "#{grindstone} [data-agrees=catalog_number]",
               "Same catalogue number"
             )

      assert has_element?(
               page,
               "#{grindstone} [data-disagrees=tracks]",
               "Different number of tracks"
             )

      assert has_element?(
               page,
               "#{grindstone} [data-disagrees=tracklist]",
               "Different track titles"
             )

      assert has_element?(page, "#{grindstone} li", "10 tracks")
      assert has_element?(page, "#{grindstone} summary", "0 of 2 titles match this edition")
      assert has_element?(page, "#{grindstone} [data-match]", "% match")

      # Each release folds on its own, and its header says what it found.
      assert has_element?(page, "#{shining} button", "Best match")
      page |> element("#discogs-release-#{release("Grindstone").id}-toggle") |> render_click()
      refute has_element?(page, grindstone)
      page |> element("#discogs-release-#{release("Grindstone").id}-toggle") |> render_click()
      assert has_element?(page, grindstone)

      page |> element("#{animal} li:first-child button", "Yes, this is it") |> render_click()
      refute has_element?(page, animal)

      page |> element("#{grindstone}-dismiss") |> render_click()
      assert has_element?(page, "#discogs-editions-empty")
    end

    test "a matched Release says so; an unlinked one can search again or take a link", %{
      conn: conn
    } do
      hwp = release("Blackjazz Live at the Heavy Water Plant")
      {:ok, page, _html} = live(conn, ~p"/releases/#{hwp.id}")
      assert has_element?(page, "#discogs-link-origin", "Matched from your Edition details")
      refute has_element?(page, "#discogs-edition")

      page |> element("#discogs-unlink") |> render_click()
      assert has_element?(page, "#discogs-edition")

      page |> form("#discogs-edition-search-form", query: "") |> render_submit()
      assert has_element?(page, "#discogs-edition-searching")
      Oban.drain_queue(queue: :discogs, with_safety: false)
      assert has_element?(page, "#discogs-edition li", "You unlinked this before.")

      page
      |> form("#discogs-edition-add-form", url: "https://www.discogs.com/release/30001")
      |> render_submit()

      Oban.drain_queue(queue: :discogs, with_safety: false)
      assert has_element?(page, "#discogs-link-origin", "Added by")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "can't open the page or see the picker", %{conn: conn} do
      assert {:error, {:redirect, _}} = live(conn, ~p"/releases/discogs")

      {:ok, page, _html} = live(conn, ~p"/releases/#{release("Animal").id}")
      refute has_element?(page, "#discogs-edition")

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      refute has_element?(overview, "#attention-discogs-editions")
    end
  end
end
