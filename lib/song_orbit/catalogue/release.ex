defmodule SongOrbit.Catalogue.Release do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "releases" do
    field :title, :string
    # The album artist; "Various Artists" for compilations without one.
    belongs_to :artist, SongOrbit.Catalogue.Artist
    field :date, :string
    field :year, :integer
    field :compilation, :boolean, default: false
    field :musicbrainz_id, Ecto.UUID
    field :grouping_key, :string

    has_many :tracks, SongOrbit.Catalogue.Track

    timestamps(type: :utc_datetime)
  end
end
