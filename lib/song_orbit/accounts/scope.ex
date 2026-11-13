defmodule SongOrbit.Accounts.Scope do
  @moduledoc """
  Who is making a request. Passed to context functions so they can check
  permissions and record who initiated a change.
  """

  alias SongOrbit.Accounts.User

  defstruct user: nil

  @type t :: %__MODULE__{user: User.t() | nil}

  def for_user(%User{} = user), do: %__MODULE__{user: user}
  def for_user(nil), do: nil
end
