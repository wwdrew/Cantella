defmodule CantellaWeb.TidalLiveTest do
  # The credentials are app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.TidalFixtures

  describe "as an Admin" do
    setup :log_in_admin

    test "without credentials, says how to switch TIDAL on", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(view, "#tidal-status[data-status=not-configured]", "TIDAL_CLIENT_ID")
    end

    test "with credentials, it's on; refused, it's flagged in Needs attention", %{conn: conn} do
      connect_tidal()
      stub_tidal()

      {:ok, view, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(view, "#tidal-status[data-status=connected]")

      Application.put_env(:cantella, :tidal_client_secret, "wrong")
      {:error, :refused} = Cantella.Tidal.similar("5005")
      assert has_element?(view, "#tidal-status[data-status=refused]")

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-tidal-refused")
    end

    test "sets the catalogue country", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(view, "#country[value=US]")

      view |> form("#country-form", %{country: "Norway"}) |> render_submit()
      assert render(view) =~ "two-letter country code"

      view |> form("#country-form", %{country: "gb"}) |> render_submit()
      assert has_element?(view, "#country[value=GB]")
    end
  end
end
