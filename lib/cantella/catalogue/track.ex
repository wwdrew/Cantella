defmodule Cantella.Catalogue.Track do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "tracks" do
    belongs_to :release, Cantella.Catalogue.Release
    belongs_to :recording, Cantella.Catalogue.Recording
    belongs_to :artist, Cantella.Catalogue.Artist
    field :title, :string
    field :disc_number, :integer, default: 1
    field :track_number, :integer
    field :position_key, :string

    # More than one present Audio File means a Duplicate.
    has_many :audio_files, Cantella.Library.AudioFile

    timestamps(type: :utc_datetime)
  end
end
