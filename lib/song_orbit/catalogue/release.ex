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

    # The kinds of Audio File present for this Release, best first, e.g.
    # [%{format: :flac, resolution: {24, 96_000}}, %{format: :mp3, resolution: nil}].
    # Resolution is only kept for FLAC above or below CD quality.
    field :file_types, {:array, :map}, virtual: true, default: []

    timestamps(type: :utc_datetime)
  end
end
