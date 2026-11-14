defmodule SongOrbit.Catalogue.Artist do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "artists" do
    field :name, :string
    field :sort_name, :string
    field :name_key, :string
    field :musicbrainz_id, Ecto.UUID

    has_many :releases, SongOrbit.Catalogue.Release

    timestamps(type: :utc_datetime)
  end
end
