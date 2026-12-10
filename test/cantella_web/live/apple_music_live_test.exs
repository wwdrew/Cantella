defmodule CantellaWeb.AppleMusicLiveTest do
  # The key is app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.AppleMusicFixtures

  describe "as an Admin" do
    setup :log_in_admin

    test "without a key, says how to switch Apple Music on", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/integrations")

      assert has_element?(
               view,
               "#apple-music-status[data-status=not-configured]",
               "APPLE_MUSIC_PRIVATE_KEY"
             )
    end

    test "with a key, it's on; refused, it's flagged in Needs attention", %{conn: conn} do
      connect_apple_music()
      stub_apple_music(&(&1 |> Plug.Conn.put_status(401) |> Req.Test.json(%{})))

      {:ok, view, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(view, "#apple-music-status[data-status=connected]")

      {:error, :refused} = Cantella.AppleMusic.similar(%{name: "Shining", id: "7007"})
      assert has_element?(view, "#apple-music-status[data-status=refused]")

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-apple-music-refused")
    end
  end
end
