defmodule Cantella.Acquisition.Indexer do
  @moduledoc """
  One of Prowlarr's indexers, as last read from Prowlarr (#119), with
  Cantella's own backing off of it when its searches fail.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "acquisition_indexers" do
    field :prowlarr_id, :integer
    field :name, :string
    field :protocol, :string
    field :priority, :integer, default: 25
    field :enabled, :boolean, default: true
    field :music_search, :boolean, default: false
    field :categories, {:array, :integer}, default: []
    field :failures, :integer, default: 0
    field :failing_since, :utc_datetime_usec
    field :backoff_until, :utc_datetime_usec
    field :last_error, :string
    field :seen_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @doc "Whether it lists music: any category in Torznab's Audio range."
  def music?(%__MODULE__{categories: categories}), do: Enum.any?(categories, &(&1 in 3000..3999))

  @doc "Whether it's backed off at `now`."
  def backed_off?(%__MODULE__{backoff_until: nil}, _now), do: false
  def backed_off?(%__MODULE__{backoff_until: until}, now), do: DateTime.compare(until, now) == :gt
end
