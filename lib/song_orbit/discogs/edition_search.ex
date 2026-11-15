defmodule SongOrbit.Discogs.EditionSearch do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # Looking for a Release's edition on Discogs (SongOrbit.Discogs.Editions).
  schema "discogs_edition_searches" do
    belongs_to :release, SongOrbit.Catalogue.Release
    field :searched_at, :utc_datetime
    field :outcome, Ecto.Enum, values: [:linked, :waiting, :none]
    field :dismissed_at, :utc_datetime

    has_many :candidates, SongOrbit.Discogs.EditionCandidate,
      foreign_key: :search_id,
      preload_order: [asc: :position]

    timestamps(type: :utc_datetime)
  end
end
