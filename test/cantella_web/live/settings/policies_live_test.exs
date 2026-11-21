defmodule CantellaWeb.Settings.PoliciesLiveTest do
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Cantella.Policies

  describe "as an Admin" do
    setup :log_in_admin

    test "lists Policies, switches one on, and runs it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/policies")
      assert has_element?(view, "#policy-fill_agreed", "Fill empty fields where sources agree")
      refute Policies.enabled?("fill_agreed")

      view |> element("#policy-fill_agreed-toggle") |> render_click()
      assert Policies.enabled?("fill_agreed")

      view |> element("#policy-fill_agreed-run") |> render_click()
      html = render(view)
      assert html =~ "Nothing new to propose" or html =~ "Proposed"
    end
  end

  test "only Admins", %{conn: conn} do
    %{conn: conn} = log_in_editor(%{conn: conn})
    assert {:error, {:redirect, _}} = live(conn, ~p"/settings/policies")
  end
end
