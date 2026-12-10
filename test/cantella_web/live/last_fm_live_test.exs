defmodule CantellaWeb.LastFmLiveTest do
  # The key is app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.LastFmFixtures

  describe "as an Admin" do
    setup :log_in_admin

    test "without a key, says how to switch Last.fm on", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(view, "#lastfm-status[data-status=not-configured]", "LASTFM_KEY")
    end

    test "with a key, it's on; refused, it's flagged in Needs attention", %{conn: conn} do
      connect_lastfm()

      {:ok, view, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(view, "#lastfm-status[data-status=connected]")
      assert has_element?(view, "#lastfm-last-answer", "Never")

      stub_lastfm(&Req.Test.json(&1, %{"error" => 10, "message" => "Invalid API key"}))
      {:error, :refused} = Cantella.LastFm.similar(name: "Shining")

      assert has_element?(view, "#lastfm-status[data-status=refused]")

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-lastfm-refused", "Last.fm refused the key")
    end
  end
end
