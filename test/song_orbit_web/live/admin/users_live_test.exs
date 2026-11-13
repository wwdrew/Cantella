defmodule SongOrbitWeb.Admin.UsersLiveTest do
  use SongOrbitWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import SongOrbit.AccountsFixtures

  alias SongOrbit.Repo

  describe "as an Admin" do
    setup :log_in_admin

    test "lists Users", %{conn: conn, user: admin} do
      other = user_fixture(:editor)
      {:ok, view, _html} = live(conn, ~p"/admin/users")
      assert has_element?(view, "#users-#{admin.id}")
      assert has_element?(view, "#users-#{other.id}")
    end

    test "adds a User with the chosen role", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/users")

      view
      |> form("#new-user-form",
        user: %{username: "sam", password: valid_password()},
        role: "editor"
      )
      |> render_submit()

      assert %{role: :editor} = Repo.get_by!(SongOrbit.Accounts.User, username: "sam")
    end

    test "changes a User's role", %{conn: conn} do
      other = user_fixture(:viewer)
      {:ok, view, _html} = live(conn, ~p"/admin/users")

      view |> form("#role-#{other.id}", %{role: "editor"}) |> render_change()

      assert Repo.reload!(other).role == :editor
    end

    test "refuses to demote the last Admin", %{conn: conn, user: admin} do
      {:ok, view, _html} = live(conn, ~p"/admin/users")

      html = view |> form("#role-#{admin.id}", %{role: "viewer"}) |> render_change()

      assert html =~ "at least one enabled Admin"
      assert Repo.reload!(admin).role == :admin
    end

    test "disables and re-enables a User", %{conn: conn} do
      other = user_fixture(:viewer)
      {:ok, view, _html} = live(conn, ~p"/admin/users")

      view |> element("#disable-#{other.id}") |> render_click()
      assert Repo.reload!(other).disabled_at

      view |> element("#enable-#{other.id}") |> render_click()
      refute Repo.reload!(other).disabled_at
    end
  end

  for role <- [:editor, :viewer] do
    describe "as #{role}" do
      setup context, do: log_in_as_role(context, unquote(role))

      test "can't open the Users page", %{conn: conn} do
        assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/admin/users")
      end

      test "has no Users link", %{conn: conn} do
        refute html_response(get(conn, ~p"/"), 200) =~ ~s(id="nav-users")
      end
    end
  end

  defp log_in_as_role(context, :editor), do: log_in_editor(context)
  defp log_in_as_role(context, :viewer), do: log_in_viewer(context)
end
