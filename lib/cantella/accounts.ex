defmodule Cantella.Accounts do
  @moduledoc """
  Users, their roles, and login sessions.
  """

  import Ecto.Query

  alias Cantella.Repo
  alias Cantella.Authorization
  alias Cantella.Accounts.{Scope, User, UserToken}

  # Serialises first-run setup and admin-count checks so two concurrent
  # requests can't both create "the first Admin" or remove the last one.
  @admin_lock_key 7_301_001

  ## First-run setup

  @doc "True until the first User has been created."
  def setup_required?, do: not Repo.exists?(User)

  @doc "Creates the first User as an Admin. Fails once any User exists."
  def create_first_admin(attrs) do
    with_admin_lock(fn ->
      if setup_required?() do
        %User{role: :admin} |> User.create_changeset(attrs) |> Repo.insert()
      else
        {:error, :already_set_up}
      end
    end)
  end

  ## Managing Users (Admin only)

  def list_users(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :manage_users) do
      {:ok, Repo.all(from u in User, order_by: u.username)}
    end
  end

  def get_user!(id), do: Repo.get!(User, id)

  def change_new_user(attrs \\ %{}), do: User.create_changeset(%User{}, attrs)

  def create_user(%Scope{} = scope, attrs, role) do
    with :ok <- Authorization.authorize(scope, :manage_users) do
      %User{}
      |> User.create_changeset(attrs)
      |> Ecto.Changeset.change(role: role)
      |> Repo.insert()
    end
  end

  def update_user_role(%Scope{} = scope, %User{} = user, role) do
    with :ok <- Authorization.authorize(scope, :manage_users) do
      with_admin_lock(fn ->
        user = Repo.get!(User, user.id)

        with :ok <- keeps_an_admin(user, role: role) do
          user |> User.role_changeset(role) |> Repo.update()
        end
      end)
    end
  end

  def reset_user_password(%Scope{} = scope, %User{} = user, attrs) do
    with :ok <- Authorization.authorize(scope, :manage_users) do
      Repo.transact(fn ->
        with {:ok, user} <- user |> User.password_changeset(attrs) |> Repo.update() do
          Repo.delete_all(UserToken.by_user_query(user))
          {:ok, user}
        end
      end)
    end
  end

  @doc """
  A User changes their own password, giving the current one. Every session
  they have ends, this one included.
  """
  def change_own_password(%Scope{user: %User{id: id}}, current, new) do
    user = Repo.get!(User, id)

    if User.valid_password?(user, current) do
      Repo.transact(fn ->
        with {:ok, user} <-
               user |> User.password_changeset(%{password: new}) |> Repo.update() do
          Repo.delete_all(UserToken.by_user_query(user))
          {:ok, user}
        end
      end)
    else
      {:error, :wrong_password}
    end
  end

  @doc "Disables a User and ends their sessions. Their history is kept."
  def disable_user(%Scope{} = scope, %User{} = user) do
    with :ok <- Authorization.authorize(scope, :manage_users) do
      with_admin_lock(fn ->
        user = Repo.get!(User, user.id)

        with :ok <- keeps_an_admin(user, disabled: true) do
          Repo.delete_all(UserToken.by_user_query(user))
          user |> Ecto.Changeset.change(disabled_at: DateTime.utc_now(:second)) |> Repo.update()
        end
      end)
    end
  end

  def enable_user(%Scope{} = scope, %User{} = user) do
    with :ok <- Authorization.authorize(scope, :manage_users) do
      user |> Ecto.Changeset.change(disabled_at: nil) |> Repo.update()
    end
  end

  # Refuses a change that would leave no enabled Admin.
  defp keeps_an_admin(%User{role: :admin, disabled_at: nil} = user, change) do
    losing_admin? =
      Keyword.get(change, :disabled, false) or Keyword.get(change, :role, :admin) != :admin

    other_admins =
      Repo.aggregate(
        from(u in User, where: u.role == :admin and is_nil(u.disabled_at) and u.id != ^user.id),
        :count
      )

    if losing_admin? and other_admins == 0, do: {:error, :last_admin}, else: :ok
  end

  defp keeps_an_admin(_user, _change), do: :ok

  defp with_admin_lock(fun) do
    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock($1)", [@admin_lock_key])
      fun.()
    end)
  end

  ## Login and sessions

  @doc "Returns the enabled User with this username and password, or nil."
  def get_user_by_username_and_password(username, password)
      when is_binary(username) and is_binary(password) do
    user = Repo.one(from u in User, where: u.username == ^username and is_nil(u.disabled_at))
    if User.valid_password?(user, password), do: user
  end

  def generate_user_session_token(%User{} = user) do
    {token, user_token} = UserToken.build_session_token(user)
    Repo.insert!(user_token)
    token
  end

  def get_user_by_session_token(token) do
    case Repo.one(UserToken.verify_session_token_query(token)) do
      nil ->
        nil

      {user, last_used} ->
        touch_session(token, last_used)
        user
    end
  end

  # Written at most hourly, so a page load doesn't cost a write.
  defp touch_session(token, last_used) do
    now = DateTime.utc_now(:second)

    if is_nil(last_used) or DateTime.diff(now, last_used) >= 3600 do
      token
      |> UserToken.by_token_and_context_query("session")
      |> Repo.update_all(set: [last_used_at: now])
    end
  end

  def delete_user_session_token(token) do
    Repo.delete_all(UserToken.by_token_and_context_query(token, "session"))
    :ok
  end
end
