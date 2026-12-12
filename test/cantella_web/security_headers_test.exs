defmodule CantellaWeb.SecurityHeadersTest do
  use CantellaWeb.ConnCase, async: false

  import Cantella.AccountsFixtures
  import Ecto.Query

  alias Cantella.{Accounts, Repo}
  alias Cantella.Accounts.UserToken

  test "pages allow only Cantella's own scripts", %{conn: conn} do
    conn = conn |> log_in_user(user_fixture(:admin)) |> get(~p"/")
    html = html_response(conn, 200)
    [policy] = get_resp_header(conn, "content-security-policy")

    assert policy =~ "default-src 'self'"
    assert [_, nonce] = Regex.run(~r/script-src 'self' 'nonce-([^']+)'/, policy)
    refute policy =~ "unsafe-eval"
    # The one inline script carries the nonce.
    assert html =~ ~s(<script nonce="#{nonce}">)
    refute html =~ "<script>"
  end

  test "the session cookie is https-only when the request came over https", %{conn: conn} do
    user_fixture(:admin, %{username: "owner"})
    params = [user: %{username: "owner", password: valid_password()}]

    secure = fn conn -> conn.resp_cookies["_cantella_key"][:secure] == true end

    assert conn |> post("https://www.example.com/login", params) |> secure.()
    refute conn |> post(~p"/login", params) |> secure.()
  end

  describe "a session" do
    setup do
      user = user_fixture(:viewer)
      %{user: user, token: Accounts.generate_user_session_token(user)}
    end

    defp age(field, days) do
      at = DateTime.utc_now(:second) |> DateTime.add(-days, :day)
      Repo.update_all(from(t in UserToken), set: [{field, at}])
    end

    test "ends after 14 days unused", %{token: token} do
      age(:inserted_at, 15)
      refute Accounts.get_user_by_session_token(token)
    end

    test "carries on while it's used, up to 30 days", %{user: user, token: token} do
      age(:inserted_at, 20)
      age(:last_used_at, 1)
      assert Accounts.get_user_by_session_token(token).id == user.id
      # Using it moved the clock on.
      assert DateTime.diff(DateTime.utc_now(), Repo.one!(UserToken).last_used_at) < 60

      age(:inserted_at, 31)
      refute Accounts.get_user_by_session_token(token)
    end
  end
end
