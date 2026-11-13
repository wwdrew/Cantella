defmodule SongOrbit.Authorization do
  @moduledoc """
  The single place that decides what each role may do. See GLOSSARY.md for
  Admin, Editor and Viewer.
  """

  alias SongOrbit.Accounts.{Scope, User}

  @viewer [:view_library]
  @editor @viewer ++ [:edit_library, :retry_jobs]
  @admin @editor ++ [:manage_users, :manage_settings, :manage_storage_roots]

  @permissions %{viewer: @viewer, editor: @editor, admin: @admin}

  @type action ::
          :view_library
          | :edit_library
          | :retry_jobs
          | :manage_users
          | :manage_settings
          | :manage_storage_roots

  @spec can?(Scope.t() | User.t() | nil, action) :: boolean
  def can?(%Scope{user: user}, action), do: can?(user, action)

  def can?(%User{disabled_at: nil, role: role}, action),
    do: action in Map.fetch!(@permissions, role)

  def can?(_, _action), do: false

  @doc "Like `can?/2` but returns `:ok` or `{:error, :unauthorized}` for use in `with`."
  def authorize(subject, action) do
    if can?(subject, action), do: :ok, else: {:error, :unauthorized}
  end
end
