defmodule SongOrbit.Settings do
  @moduledoc "Library-wide settings, stored one row per key."

  use Ecto.Schema

  alias SongOrbit.Repo

  @primary_key {:key, :string, autogenerate: false}

  schema "settings" do
    # Wrapped as %{"value" => value}, so any JSON value fits.
    field :value, :map
    timestamps(type: :utc_datetime)
  end

  @doc "A setting's value, or `default` when it isn't set."
  def get(key, default \\ nil) do
    case Repo.get(__MODULE__, key) do
      %__MODULE__{value: %{"value" => value}} -> value
      nil -> default
    end
  end

  @doc "Sets a setting; nil removes it."
  def put(key, nil) do
    with %__MODULE__{} = setting <- Repo.get(__MODULE__, key), do: Repo.delete!(setting)
    :ok
  end

  def put(key, value) do
    Repo.insert!(%__MODULE__{key: key, value: %{"value" => value}},
      on_conflict: {:replace, [:value, :updated_at]},
      conflict_target: :key
    )

    :ok
  end
end
