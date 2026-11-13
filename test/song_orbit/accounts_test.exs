defmodule SongOrbit.AccountsTest do
  use SongOrbit.DataCase, async: true

  import SongOrbit.AccountsFixtures

  alias SongOrbit.Accounts
  alias SongOrbit.Accounts.User

  describe "first-run setup" do
    test "creates the first User as an Admin, then refuses" do
      assert Accounts.setup_required?()

      assert {:ok, %User{role: :admin}} =
               Accounts.create_first_admin(%{username: "drew", password: valid_password()})

      refute Accounts.setup_required?()

      assert {:error, :already_set_up} =
               Accounts.create_first_admin(%{username: "intruder", password: valid_password()})
    end

    test "validates username and password" do
      assert {:error, changeset} =
               Accounts.create_first_admin(%{username: "a b", password: "short"})

      assert %{username: [_], password: [_]} = errors_on(changeset)
    end
  end

  describe "create_user/3" do
    test "the role comes from the caller, never from params" do
      admin = scope_fixture(:admin)
      params = %{"username" => "kid", "password" => valid_password(), "role" => "admin"}
      assert {:ok, %User{role: :viewer}} = Accounts.create_user(admin, params, :viewer)
    end

    test "only Admins may create Users" do
      for role <- [:editor, :viewer] do
        params = %{username: unique_username(), password: valid_password()}

        assert {:error, :unauthorized} =
                 Accounts.create_user(scope_fixture(role), params, :viewer)
      end
    end

    test "usernames are unique regardless of case" do
      user_fixture(:viewer, username: "Drew")
      params = %{username: "drew", password: valid_password()}
      assert {:error, changeset} = Accounts.create_user(scope_fixture(:admin), params, :viewer)
      assert "has already been taken" in errors_on(changeset).username
    end
  end

  describe "keeping an Admin" do
    setup do
      scope = scope_fixture(:admin)
      %{scope: scope, admin: scope.user}
    end

    test "the last enabled Admin can't be demoted or disabled", %{scope: scope, admin: admin} do
      assert {:error, :last_admin} = Accounts.update_user_role(scope, admin, :editor)
      assert {:error, :last_admin} = Accounts.disable_user(scope, admin)
      assert Repo.reload!(admin).role == :admin
    end

    test "an Admin can be demoted when another enabled Admin exists", %{
      scope: scope,
      admin: admin
    } do
      user_fixture(:admin)
      assert {:ok, %User{role: :editor}} = Accounts.update_user_role(scope, admin, :editor)
    end

    test "a disabled Admin doesn't count", %{scope: scope, admin: admin} do
      other = user_fixture(:admin)
      {:ok, _} = Accounts.disable_user(scope, other)
      assert {:error, :last_admin} = Accounts.update_user_role(scope, admin, :viewer)
    end

    test "checks the stored role, not a stale struct", %{scope: scope, admin: admin} do
      stale = %{admin | role: :viewer}
      assert {:error, :last_admin} = Accounts.disable_user(scope, stale)
    end
  end

  describe "login and sessions" do
    test "finds an enabled User by username (any case) and password" do
      user = user_fixture(:viewer, username: "Sam")
      assert %User{id: id} = Accounts.get_user_by_username_and_password("sam", valid_password())
      assert id == user.id
      refute Accounts.get_user_by_username_and_password("sam", "wrong password!")
      refute Accounts.get_user_by_username_and_password("nobody", valid_password())
    end

    test "disabling a User blocks login and ends existing sessions" do
      user = user_fixture(:viewer)
      token = Accounts.generate_user_session_token(user)
      assert Accounts.get_user_by_session_token(token)

      {:ok, _} = Accounts.disable_user(scope_fixture(:admin), user)

      refute Accounts.get_user_by_session_token(token)
      refute Accounts.get_user_by_username_and_password(user.username, valid_password())
    end

    test "re-enabling a User allows login again" do
      admin = scope_fixture(:admin)
      user = user_fixture(:viewer)
      {:ok, user} = Accounts.disable_user(admin, user)
      {:ok, _} = Accounts.enable_user(admin, user)
      assert Accounts.get_user_by_username_and_password(user.username, valid_password())
    end

    test "resetting a password ends existing sessions" do
      user = user_fixture(:viewer)
      token = Accounts.generate_user_session_token(user)
      new = "another long password"
      {:ok, _} = Accounts.reset_user_password(scope_fixture(:admin), user, %{password: new})

      refute Accounts.get_user_by_session_token(token)
      assert Accounts.get_user_by_username_and_password(user.username, new)
    end

    test "deleting a session token logs it out" do
      token = Accounts.generate_user_session_token(user_fixture(:viewer))
      :ok = Accounts.delete_user_session_token(token)
      refute Accounts.get_user_by_session_token(token)
    end
  end
end
