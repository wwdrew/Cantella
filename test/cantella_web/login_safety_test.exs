defmodule CantellaWeb.LoginSafetyTest do
  use CantellaWeb.ConnCase, async: false

  import Cantella.AccountsFixtures
  import Phoenix.LiveViewTest

  alias Cantella.Accounts

  defp try_login(conn, username, password),
    do: post(conn, ~p"/login", user: %{username: username, password: password})

  test "five wrong passwords and no more are tried for a while", %{conn: conn} do
    user = scope_fixture(:editor).user

    for _ <- 1..5 do
      assert conn |> try_login(user.username, "wrong password") |> html_response(200) =~
               "Invalid username or password."
    end

    # Even the right one now.
    assert conn |> try_login(user.username, valid_password()) |> html_response(200) =~
             "Too many wrong passwords"
  end

  # Through a reverse proxy: every request comes from the proxy, which names
  # the real client (#265).
  defp via_proxy(conn, client) do
    %{conn | remote_ip: {172, 18, 0, 2}}
    |> Plug.Conn.put_req_header("x-forwarded-for", client)
  end

  test "behind a proxy, someone guessing from elsewhere doesn't lock you out", %{conn: conn} do
    user = scope_fixture(:editor).user

    for _ <- 1..5,
        do: conn |> via_proxy("203.0.113.9") |> try_login(user.username, "wrong password")

    assert conn
           |> via_proxy("203.0.113.9")
           |> try_login(user.username, valid_password())
           |> html_response(200) =~ "Too many wrong passwords"

    assert conn
           |> via_proxy("198.51.100.7")
           |> try_login(user.username, valid_password())
           |> redirected_to() == ~p"/"
  end

  test "a request from outside can't dodge the limit by naming another address", %{conn: conn} do
    user = scope_fixture(:editor).user
    outside = %{conn | remote_ip: {198, 51, 100, 40}}

    for n <- 1..5 do
      outside
      |> Plug.Conn.put_req_header("x-forwarded-for", "203.0.113.#{n}")
      |> try_login(user.username, "wrong password")
    end

    assert outside
           |> Plug.Conn.put_req_header("x-forwarded-for", "203.0.113.99")
           |> try_login(user.username, valid_password())
           |> html_response(200) =~ "Too many wrong passwords"
  end

  test "one address can't work through a list of usernames", %{conn: conn} do
    user = scope_fixture(:editor).user

    for n <- 1..20,
        do: conn |> via_proxy("203.0.113.50") |> try_login("nobody-#{n}", "wrong password")

    assert conn
           |> via_proxy("203.0.113.50")
           |> try_login(user.username, valid_password())
           |> html_response(200) =~ "Too many wrong passwords"

    assert conn
           |> via_proxy("203.0.113.51")
           |> try_login(user.username, valid_password())
           |> redirected_to() == ~p"/"
  end

  test "a User changes their own password, which signs them out", %{conn: conn} do
    user = scope_fixture(:viewer).user
    conn = log_in_user(conn, user)
    {:ok, page, _} = live(conn, ~p"/settings/you")

    assert page
           |> form("#password-form", current: "not it at all", new: "a new password!")
           |> render_submit() =~ "That isn&#39;t your current password."

    assert {:error, {:redirect, %{to: "/login"}}} =
             page
             |> form("#password-form", current: valid_password(), new: "a new password!")
             |> render_submit()

    assert Accounts.get_user_by_username_and_password(user.username, "a new password!")
    refute Accounts.get_user_by_username_and_password(user.username, valid_password())
    assert conn |> recycle() |> get(~p"/") |> redirected_to() == ~p"/login"
  end
end
