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
    field :artwork_hash, :string
    field :artwork_checked_at, :utc_datetime

    has_many :tracks, SongOrbit.Catalogue.Track

    # The types of Audio File present for this Release, best first
    # (SongOrbit.Library.FileType).
    field :file_types, {:array, :map}, virtual: true, default: []
    field :track_count, :integer, virtual: true

    timestamps(type: :utc_datetime)
  end
end
