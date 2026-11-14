defmodule SongOrbit.Catalogue.Recording do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # Tracks share a Recording only on audio evidence (ADR-0003). For now that
  # means an embedded MusicBrainz recording ID; otherwise each Track has its own.
  schema "recordings" do
    field :title, :string
    belongs_to :artist, SongOrbit.Catalogue.Artist
    field :length_ms, :integer
    field :musicbrainz_id, Ecto.UUID

    has_many :tracks, SongOrbit.Catalogue.Track

    timestamps(type: :utc_datetime)
  end
end
