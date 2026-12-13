defmodule CantellaWeb.RecallTest do
  # Remembered answers are app-wide and switched off under test; these turn
  # them on, so they run alone.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup do
    Application.put_env(:cantella, :recent_results, true)
    :ets.delete_all_objects(Cantella.Recent)

    on_exit(fn ->
      Application.put_env(:cantella, :recent_results, false)
      :ets.delete_all_objects(Cantella.Recent)
    end)
  end

  setup :log_in_admin

  @pages ~w(/ /metadata /releases/rips /discover /discover?tab=new /discover?tab=gaps)

  test "a page opens with nothing remembered, then from what was", %{conn: conn} do
    for path <- @pages do
      # The first, static render doesn't wait for the slow part.
      assert conn |> get(path) |> html_response(200)

      {:ok, view, _html} = live(conn, path)
      render_async(view)

      {:ok, again, html} = live(conn, path)
      refute html =~ "page-loading", path
      render_async(again)
    end
  end
end
