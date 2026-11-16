defmodule SongOrbit.Artwork.Source do
  @moduledoc "The front cover a Release's linked edition has on one source."

  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "artwork_sources" do
    belongs_to :release, SongOrbit.Catalogue.Release
    field :source, :string
    field :external_id, :string
    field :images, {:array, :map}, default: []
    field :fetched_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end
end
