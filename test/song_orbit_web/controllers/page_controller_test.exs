defmodule SongOrbitWeb.PageControllerTest do
  use SongOrbitWeb.ConnCase

  describe "GET /" do
    setup :log_in_viewer

    test "shows the overview to any logged-in User", %{conn: conn, user: user} do
      conn = get(conn, ~p"/")
      assert html_response(conn, 200) =~ user.username
    end
  end
end
