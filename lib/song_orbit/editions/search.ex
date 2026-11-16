defmodule SongOrbit.Editions.Search do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # Looking for a Release's edition in one source ("discogs" or
  # "musicbrainz"), from its Edition details (SongOrbit.Editions).
  schema "edition_searches" do
    belongs_to :release, SongOrbit.Catalogue.Release
    field :source, :string
    field :searched_at, :utc_datetime
    field :outcome, Ecto.Enum, values: [:linked, :waiting, :none]
    field :dismissed_at, :utc_datetime

    has_many :candidates, SongOrbit.Editions.Candidate,
      foreign_key: :search_id,
      preload_order: [asc: :position]

    timestamps(type: :utc_datetime)
  end
end
