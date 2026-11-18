defmodule Cantella.Accounts.User do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @roles [:admin, :editor, :viewer]

  @type t :: %__MODULE__{}

  schema "users" do
    field :username, :string
    field :password, :string, virtual: true, redact: true
    field :hashed_password, :string, redact: true
    field :role, Ecto.Enum, values: @roles
    field :disabled_at, :utc_datetime
    field :job_failures_seen_at, :utc_datetime_usec

    timestamps(type: :utc_datetime)
  end

  def roles, do: @roles

  @doc "Changeset for creating a User. The role is set by the caller, never cast from params."
  def create_changeset(user, attrs) do
    user
    |> cast(attrs, [:username, :password])
    |> validate_username()
    |> validate_password()
  end

  def password_changeset(user, attrs) do
    user
    |> cast(attrs, [:password])
    |> validate_password()
  end

  def role_changeset(user, role) do
    user
    |> change(role: role)
    |> validate_inclusion(:role, @roles)
  end

  defp validate_username(changeset) do
    changeset
    |> validate_required([:username])
    |> validate_length(:username, min: 2, max: 40)
    |> validate_format(:username, ~r/^[a-zA-Z0-9._-]+$/,
      message: "may only contain letters, numbers, dots, dashes and underscores"
    )
    |> unsafe_validate_unique(:username, Cantella.Repo)
    |> unique_constraint(:username)
  end

  defp validate_password(changeset) do
    changeset
    |> validate_required([:password])
    |> validate_length(:password, min: 10, max: 72)
    |> hash_password()
  end

  defp hash_password(changeset) do
    case get_change(changeset, :password) do
      password when changeset.valid? and is_binary(password) ->
        changeset
        |> put_change(:hashed_password, Bcrypt.hash_pwd_salt(password))
        |> delete_change(:password)

      _ ->
        changeset
    end
  end

  @doc "Checks a password, doing a dummy hash when there's no user so timing doesn't reveal usernames."
  def valid_password?(%__MODULE__{hashed_password: hashed}, password)
      when is_binary(hashed) and byte_size(password) > 0,
      do: Bcrypt.verify_pass(password, hashed)

  def valid_password?(_, _) do
    Bcrypt.no_user_verify()
    false
  end
end
