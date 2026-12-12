defmodule Cantella.AccountsFixtures do
  @moduledoc false

  alias Cantella.Repo
  alias Cantella.Accounts.{Scope, User}

  def valid_password, do: "correct horse battery"

  def unique_username, do: "user#{System.unique_integer([:positive])}"

  @doc "Inserts a User directly, bypassing permission checks."
  def user_fixture(role \\ :viewer, attrs \\ %{}) do
    attrs = Enum.into(attrs, %{username: unique_username(), password: valid_password()})
    %User{role: role} |> User.create_changeset(attrs) |> Repo.insert!()
  end

  def scope_fixture(role \\ :admin), do: Scope.for_user(user_fixture(role))
end
