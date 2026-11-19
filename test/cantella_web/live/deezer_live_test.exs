defmodule CantellaWeb.DeezerLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  describe "as an Admin" do
    setup :log_in_admin

    test "Deezer is on to start, and turns off and on", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(view, "#deezer-enabled[checked]")

      view |> form("#deezer-form", %{enabled: "false"}) |> render_change()
      refute has_element?(view, "#deezer-enabled[checked]")
      refute Cantella.Deezer.enabled?()

      view |> form("#deezer-form", %{enabled: "true"}) |> render_change()
      assert has_element?(view, "#deezer-enabled[checked]")
    end
  end
end
