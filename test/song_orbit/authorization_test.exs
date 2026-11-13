defmodule SongOrbit.AuthorizationTest do
  use ExUnit.Case, async: true

  alias SongOrbit.Authorization
  alias SongOrbit.Accounts.{Scope, User}

  @actions [
    :view_library,
    :edit_library,
    :retry_jobs,
    :manage_users,
    :manage_settings,
    :manage_storage_roots
  ]

  defp allowed(role), do: Enum.filter(@actions, &Authorization.can?(%User{role: role}, &1))

  test "Viewers may only browse" do
    assert allowed(:viewer) == [:view_library]
  end

  test "Editors may change the library but not manage the app" do
    assert allowed(:editor) == [:view_library, :edit_library, :retry_jobs]
  end

  test "Admins may do everything" do
    assert allowed(:admin) == @actions
  end

  test "disabled Users and no User may do nothing" do
    disabled = %User{role: :admin, disabled_at: DateTime.utc_now()}
    for action <- @actions, do: refute(Authorization.can?(disabled, action))
    for action <- @actions, do: refute(Authorization.can?(nil, action))
  end

  test "accepts a Scope" do
    assert Authorization.can?(Scope.for_user(%User{role: :admin}), :manage_users)

    assert Authorization.authorize(Scope.for_user(%User{role: :viewer}), :manage_users) ==
             {:error, :unauthorized}
  end
end
