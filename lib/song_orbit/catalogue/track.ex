defmodule SongOrbit.Catalogue.Track do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "tracks" do
    belongs_to :release, SongOrbit.Catalogue.Release
    belongs_to :recording, SongOrbit.Catalogue.Recording
    belongs_to :artist, SongOrbit.Catalogue.Artist
    field :title, :string
    field :disc_number, :integer, default: 1
    field :track_number, :integer
    field :position_key, :string

    # More than one present Audio File means a Duplicate.
    has_many :audio_files, SongOrbit.Library.AudioFile

    timestamps(type: :utc_datetime)
  end
end
