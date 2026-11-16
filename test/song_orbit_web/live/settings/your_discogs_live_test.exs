defmodule SongOrbitWeb.Settings.YourDiscogsLiveTest do
  # The token is app-wide config, so these run apart from async tests.
  use SongOrbitWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import SongOrbit.DiscogsFixtures

  setup do
    connect_discogs()
    stub_discogs()
    :ok
  end

  defp drain, do: Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

  describe "as a Viewer" do
    setup :log_in_viewer

    test "gives their Discogs username and sees what was read", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/settings/you")
      refute has_element?(page, "#discogs-collection-status")

      page |> form("#discogs-username-form", username: "drew") |> render_submit()
      assert has_element?(page, "#discogs-fetching")

      drain()
      assert has_element?(page, "#discogs-collection-status", "3 in your collection")
      assert has_element?(page, "#discogs-collection-status", "1 on your wantlist")
      refute has_element?(page, "#discogs-fetching")

      page |> element("#discogs-refresh") |> render_click()
      assert has_element?(page, "#discogs-fetching")
    end

    test "is told when the collection is private, or the name is wrong", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/settings/you")
      page |> form("#discogs-username-form", username: "hidden") |> render_submit()
      drain()
      assert has_element?(page, "#discogs-collection-status", "private on Discogs")

      page |> form("#discogs-username-form", username: "not a name") |> render_submit()
      assert render(page) =~ "isn&#39;t a Discogs username"
    end
  end

  describe "without Discogs connected" do
    setup :log_in_viewer

    test "says so", %{conn: conn} do
      Application.delete_env(:song_orbit, :discogs_token)
      {:ok, page, _html} = live(conn, ~p"/settings/you")
      assert has_element?(page, "#discogs-not-connected")
    end
  end
end
