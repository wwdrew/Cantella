defmodule CantellaWeb.Settings.YourSettingsLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  describe "as a Viewer" do
    setup :log_in_viewer

    test "offers a Stop animations accessibility toggle", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/settings/you")

      assert has_element?(page, "#accessibility")
      assert has_element?(page, "#reduce-motion")
      assert has_element?(page, "#accessibility", "Stop animations")
    end
  end
end
