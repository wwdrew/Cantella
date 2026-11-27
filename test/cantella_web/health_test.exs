defmodule CantellaWeb.HealthTest do
  # Changes app-wide config, so it runs apart from async tests.
  use CantellaWeb.ConnCase, async: false

  test "/health answers 200 without logging in", %{conn: conn} do
    conn = get(conn, "/health")
    assert text_response(conn, 200) == "ok"
  end

  test "plain http is only allowed when FORCE_SSL is off" do
    conn = Plug.Test.conn(:get, "/")

    assert CantellaWeb.SSL.plain_http?(conn) == false

    Application.put_env(:cantella, :force_ssl, false)
    on_exit(fn -> Application.delete_env(:cantella, :force_ssl) end)

    assert CantellaWeb.SSL.plain_http?(conn) == true
  end
end
