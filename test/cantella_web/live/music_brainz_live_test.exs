defmodule CantellaWeb.MusicBrainzLiveTest do
  # The contact is app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Ecto.Query, only: [from: 2]
  import Cantella.MusicBrainzFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_musicbrainz()
    stub_musicbrainz()
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    shining = %{"artist" => "Shining", "album_artist" => "Shining"}

    for {folder, tags} <- [
          {"hwp",
           %{
             "album" => "Blackjazz Live at the Heavy Water Plant",
             "date" => "2024",
             "BARCODE" => "3617387955389"
           }},
          {"grindstone",
           %{"album" => "Grindstone", "date" => "2007", "CATALOGNUMBER" => "RCD2066"}},
          {"animal", %{"album" => "Animal", "date" => "2018"}}
        ],
        n <- [1, 2] do
      audio_file!(Path.join([dir, folder, "#{n}.flac"]),
        tags: Map.merge(shining, Map.merge(tags, %{"title" => "T#{n}", "track" => "#{n}"})),
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)
    :ok
  end

  defp release(title), do: Repo.get_by!(Release, title: title)

  describe "as an Editor" do
    setup :log_in_editor

    test "works through doubtful editions from Needs attention", %{conn: conn} do
      # Editions are only asked about while the album itself isn't known.
      Cantella.Repo.delete_all(
        from l in Cantella.ExternalLink, where: l.source == "musicbrainz_album"
      )

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-musicbrainz-editions", "Animal, Grindstone")

      {:ok, metadata, _html} = live(conn, ~p"/metadata")

      assert has_element?(
               metadata,
               "#review-from-sources #attention-musicbrainz-editions",
               "Animal, Grindstone"
             )

      {:ok, page, _html} =
        overview
        |> element("#attention-musicbrainz-editions a")
        |> render_click()
        |> follow_redirect(conn, ~p"/releases/musicbrainz")

      grindstone = "#musicbrainz-edition-#{release("Grindstone").id}"
      animal = "#musicbrainz-edition-#{release("Animal").id}"

      page
      |> element("#musicbrainz-artist-#{release("Animal").artist_id}-toggle")
      |> render_click()

      assert has_element?(page, "#{grindstone} [data-disagrees=year]", "Different year")
      assert has_element?(page, "#{grindstone} li a[href^='https://musicbrainz.org/release/']")

      page |> element("#{animal} li:first-child button", "Yes, this is it") |> render_click()
      refute has_element?(page, animal)

      page |> element("#{grindstone}-dismiss") |> render_click()
      assert has_element?(page, "#musicbrainz-editions-empty")
    end

    test "a matched Release shows its link; unlinked, it offers the picker", %{conn: conn} do
      hwp = release("Blackjazz Live at the Heavy Water Plant")
      {:ok, page, _html} = live(conn, ~p"/releases/#{hwp.id}")
      assert has_element?(page, "#musicbrainz-link-origin", "Matched from your Edition details")
      refute has_element?(page, "#musicbrainz-edition")
      # Discogs isn't connected, so it asks nothing of Discogs.
      refute has_element?(page, "#discogs-edition")

      page |> element("#musicbrainz-unlink") |> render_click()
      assert has_element?(page, "#unlink-ask", "Unlink")
      page |> form("#unlink-ask") |> render_submit()
      assert has_element?(page, "#musicbrainz-edition")

      page
      |> form("#musicbrainz-edition-add-form",
        url: "https://musicbrainz.org/release/#{hwp()}"
      )
      |> render_submit()

      Oban.drain_queue(queue: :musicbrainz, with_safety: false)
      assert has_element?(page, "#musicbrainz-link-origin", "Added by")
    end
  end

  describe "as an Admin" do
    setup :log_in_admin

    test "Integrations shows MusicBrainz on or off", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(page, "#musicbrainz-status[data-status=connected]", "drew@example.com")
      assert has_element?(page, "#musicbrainz-linked", "1 Release")
      assert has_element?(page, "#discogs-status[data-status=not-configured]")

      Application.delete_env(:cantella, :musicbrainz_contact)
      {:ok, page, _html} = live(conn, ~p"/settings/integrations")

      assert has_element?(
               page,
               "#musicbrainz-status[data-status=not-configured]",
               "MUSICBRAINZ_CONTACT"
             )
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "can't open the page or see the picker", %{conn: conn} do
      assert {:error, {:redirect, _}} = live(conn, ~p"/releases/musicbrainz")
      {:ok, page, _html} = live(conn, ~p"/releases/#{release("Animal").id}")
      refute has_element?(page, "#musicbrainz-edition")
    end
  end
end
