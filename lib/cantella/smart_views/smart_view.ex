defmodule Cantella.SmartViews.SmartView do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Changeset

  alias Cantella.Accounts.User

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  # The Albums page's own query parameters; anything else is dropped.
  @param_keys ~w(q sort dir family root missing mixed check)

  @type t :: %__MODULE__{}

  schema "smart_views" do
    belongs_to :user, User
    field :name, :string
    field :params, :map, default: %{}

    timestamps(type: :utc_datetime)
  end

  def param_keys, do: @param_keys

  def create_changeset(view, attrs) do
    view
    |> cast(attrs, [:name, :params])
    |> update_change(:name, &String.trim/1)
    |> update_change(:params, &clean_params/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 60)
    |> validate_params()
    |> unique_constraint(:name, name: :smart_views_user_id_name_index, message: "is already used")
  end

  defp clean_params(params) do
    for {key, value} <- params,
        key = to_string(key),
        key in @param_keys,
        is_binary(value),
        value != "",
        into: %{},
        do: {key, String.slice(value, 0, 200)}
  end

  defp validate_params(changeset) do
    if get_field(changeset, :params) == %{},
      do: add_error(changeset, :params, "has no search or filter to save"),
      else: changeset
  end
end
