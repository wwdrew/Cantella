defmodule CantellaWeb.Settings.CapitalisationLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Cantella.Casing

  describe "as an Admin" do
    setup :log_in_admin

    test "chooses Title Case and its exceptions, and tries a title", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/settings/capitalisation")
      assert has_element?(page, "#nav-capitalisation")
      assert Casing.style() == :as_is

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
  end

  test "Editors can't change it", %{conn: conn} do
    %{conn: conn} = log_in_editor(%{conn: conn})
    assert {:error, {:redirect, _}} = live(conn, ~p"/settings/capitalisation")
  end
end
