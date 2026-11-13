defmodule SongOrbitWeb.OverviewLiveTest do
  use SongOrbitWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  setup :log_in_viewer

  test "shows the overview to any logged-in User", %{conn: conn, user: user} do
    {:ok, _view, html} = live(conn, ~p"/")
    assert html =~ "Overview"
    assert html =~ user.username
  end
end
