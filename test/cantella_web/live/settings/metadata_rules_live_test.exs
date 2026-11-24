defmodule CantellaWeb.Settings.MetadataRulesLiveTest do
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Cantella.{Casing, Policies}

  describe "as an Admin" do
    setup :log_in_admin

    test "chooses Title Case and its exceptions, and tries a title", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/settings/metadata-rules")
      assert has_element?(page, "#nav-metadata-rules")
      assert Casing.style() == :as_is
      refute has_element?(page, "#capitalisation-options")

      page |> form("#capitalisation-style-form", style: "title") |> render_change()
      assert Casing.style() == :title

      page
      |> form("#capitalisation-exceptions-form", exceptions: "deadmau5\nk.d. lang")
      |> render_submit()

      assert Casing.exceptions() == ["deadmau5", "k.d. lang"]

      page
      |> form("form[phx-change=sample]", sample: "deadmau5 live from hell")
      |> render_change()

      assert has_element?(page, "#capitalisation-sample-result", "deadmau5 Live From Hell")
    end

    test "lists Policies, switches one on, and runs it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/metadata-rules")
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
    assert {:error, {:redirect, _}} = live(conn, ~p"/settings/metadata-rules")
  end
end
