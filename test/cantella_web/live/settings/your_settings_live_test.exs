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

    test "cover borders are on until the user turns them off", %{conn: conn, user: user} do
      scope = Cantella.Accounts.Scope.for_user(user)
      {:ok, page, _html} = live(conn, ~p"/settings/you")

      assert has_element?(page, "#cover-borders[checked]")
      assert Cantella.Severity.borders?(scope)

      page |> form("#borders-form", %{"on" => "false"}) |> render_change()

      refute has_element?(page, "#cover-borders[checked]")
      refute Cantella.Severity.borders?(scope)

      page |> form("#borders-form", %{"on" => "true"}) |> render_change()
      assert Cantella.Severity.borders?(scope)
    end
  end
end
