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
