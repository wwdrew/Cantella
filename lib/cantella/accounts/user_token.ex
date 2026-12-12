defmodule Cantella.Accounts.UserToken do
  use Ecto.Schema
  import Ecto.Query

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @rand_size 32
  # A session ends this long after logging in, or sooner if it sits unused.
  @session_validity_in_days 30
  @session_idle_days 14

  schema "users_tokens" do
    field :token, :binary
    field :context, :string
    field :last_used_at, :utc_datetime
    belongs_to :user, Cantella.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc """
  Builds a session token. The raw token goes in the signed session cookie; the
  database keeps only its hash, which lets us revoke it (logout, disabling a
  User) without holding anything that logs in.
  """
  def build_session_token(user) do
    token = :crypto.strong_rand_bytes(@rand_size)
    {token, %__MODULE__{token: hash(token), context: "session", user_id: user.id}}
  end

  @doc """
  Query returning the enabled User a valid session token belongs to, and
  when the session was last used.
  """
  def verify_session_token_query(token) do
    from t in by_token_and_context_query(token, "session"),
      join: u in assoc(t, :user),
      where: t.inserted_at > ago(@session_validity_in_days, "day") and is_nil(u.disabled_at),
      where: coalesce(t.last_used_at, t.inserted_at) > ago(@session_idle_days, "day"),
      select: {u, t.last_used_at}
  end

  def by_token_and_context_query(token, context) do
    hashed = hash(token)
    from __MODULE__, where: [token: ^hashed, context: ^context]
  end

  defp hash(token), do: :crypto.hash(:sha256, token)

  def by_user_query(user) do
    from __MODULE__, where: [user_id: ^user.id]
  end
end
