defmodule CantellaWeb.UserAuthTest do
  use CantellaWeb.ConnCase, async: true

  import Cantella.AccountsFixtures

  alias Cantella.Accounts

  defp submit_setup(conn, user, code \\ "test-setup-code"),
    do: post(conn, ~p"/setup", setup_token: code, user: user)

  describe "before any User exists" do
    test "setup needs the code from the log", %{conn: conn} do
      for code <- ["", "wrong", nil] do
        conn = submit_setup(conn, %{username: "intruder", password: valid_password()}, code)
        assert html_response(conn, 200) =~ "setup code"
        refute get_session(conn, :user_token)
      end

      assert Accounts.setup_required?()
    end

    test "every page sends you to setup", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/")) == ~p"/setup"
      assert redirected_to(get(conn, ~p"/login")) == ~p"/setup"
    end

    test "setup creates the Admin and logs them in", %{conn: conn} do
      conn = submit_setup(conn, %{username: "drew", password: valid_password()})
      assert redirected_to(conn) == ~p"/"
      assert get_session(conn, :user_token)

      assert %{role: :admin} =
               Accounts.get_user_by_username_and_password("drew", valid_password())
    end

    test "setup shows validation errors", %{conn: conn} do
      conn = submit_setup(conn, %{username: "drew", password: "short"})
      assert html_response(conn, 200) =~ "should be at least 10 character"
      assert Accounts.setup_required?()
    end
  end

  describe "once set up" do
    setup do
      %{user: user_fixture(:viewer)}
    end

    test "setup is no longer reachable", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/setup")) == ~p"/login"
      conn = post(conn, ~p"/setup", user: %{username: "intruder", password: valid_password()})
      assert redirected_to(conn) == ~p"/login"
      refute Accounts.get_user_by_username_and_password("intruder", valid_password())
    end

    test "pages need a login and remember where you were going", %{conn: conn, user: user} do
      conn = get(conn, ~p"/admin/users")
      assert redirected_to(conn) == ~p"/login"

      conn =
        post(recycle_session(conn), ~p"/login",
          user: %{username: user.username, password: valid_password()}
        )

      assert redirected_to(conn) == ~p"/admin/users"
    end

    test "a wrong password shows one generic error", %{conn: conn, user: user} do
      conn = post(conn, ~p"/login", user: %{username: user.username, password: "wrong password!"})
      assert html_response(conn, 200) =~ "Invalid username or password."
      refute get_session(conn, :user_token)
    end

    test "logging out revokes the session token", %{conn: conn, user: user} do
      conn = log_in_user(conn, user)
      token = get_session(conn, :user_token)

      conn = delete(conn, ~p"/logout")
      assert redirected_to(conn) == ~p"/login"
      refute Accounts.get_user_by_session_token(token)
    end

    test "a disabled User's open session stops working", %{conn: conn, user: user} do
      conn = log_in_user(conn, user)
      {:ok, _} = Accounts.disable_user(scope_fixture(:admin), user)
      assert redirected_to(get(conn, ~p"/")) == ~p"/login"
    end
  end

  # Carries the session cookie (including the stored return path) into a new request.
  defp recycle_session(conn) do
    session = conn |> Plug.Conn.get_session()
    build_conn() |> init_test_session(session)
  end
end
