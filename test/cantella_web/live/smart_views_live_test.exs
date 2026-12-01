defmodule CantellaWeb.SmartViewsLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Cantella.SmartViews

  setup :log_in_viewer

  test "nothing to save until a search or filter is on", %{conn: conn} do
    {:ok, page, _html} = live(conn, ~p"/releases")

    refute has_element?(page, "#save-view")
    refute has_element?(page, "#smart-views")
  end

  test "saves the current search, then reopens it from Views", %{conn: conn, scope: scope} do
    {:ok, page, _html} = live(conn, ~p"/releases?q=pantera&family=lossless")

    assert has_element?(page, "#save-view")

    page |> form("#save-view-form", %{name: "Pantera FLAC"}) |> render_submit()

    assert {:ok, [view]} = SmartViews.list_smart_views(scope)
    assert view.params == %{"q" => "pantera", "family" => "lossless"}

    # Saved, so it offers no second save; it lists the view instead.
    refute has_element?(page, "#save-view")
    assert has_element?(page, "#smart-view-#{view.id}", "Pantera FLAC")

    {:ok, other, _html} = live(conn, ~p"/releases")
    other |> element("#smart-view-#{view.id} a") |> render_click()
    assert_patch(other, ~p"/releases?#{view.params}")
  end

  test "saves a Metadata filter too", %{conn: conn, scope: scope} do
    {:ok, page, _html} = live(conn, ~p"/releases?missing=musicbrainz")

    page |> form("#save-view-form", %{name: "No MusicBrainz"}) |> render_submit()

    assert {:ok, [%{params: %{"missing" => "musicbrainz"}}]} = SmartViews.list_smart_views(scope)
  end

  test "saves a Library health filter too", %{conn: conn, scope: scope} do
    {:ok, page, _html} = live(conn, ~p"/releases?check=artwork")

    page |> form("#save-view-form", %{name: "Art to fix"}) |> render_submit()

    assert {:ok, [%{params: %{"check" => "artwork"}}]} = SmartViews.list_smart_views(scope)
  end

  test "says why a name can't be used", %{conn: conn, scope: scope} do
    {:ok, _} =
      SmartViews.create_smart_view(scope, %{name: "Lossy", params: %{"family" => "lossy"}})

    {:ok, page, _html} = live(conn, ~p"/releases?q=a")
    page |> form("#save-view-form", %{name: "Lossy"}) |> render_submit()

    assert has_element?(page, "#save-view-error", "already used")
  end

  test "deletes a view", %{conn: conn, scope: scope} do
    {:ok, view} =
      SmartViews.create_smart_view(scope, %{name: "Lossy", params: %{"family" => "lossy"}})

    {:ok, page, _html} = live(conn, ~p"/releases")
    page |> element("#smart-view-#{view.id} button") |> render_click()

    refute has_element?(page, "#smart-views")
    assert {:ok, []} = SmartViews.list_smart_views(scope)
  end
end
