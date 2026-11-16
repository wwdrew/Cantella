defmodule SongOrbit.MusicBrainz.Version do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # One official release of a MusicBrainz release group: an edition to own.
  schema "musicbrainz_versions" do
    belongs_to :list, SongOrbit.MusicBrainz.VersionList
    field :mbid, :string
    field :title, :string
    field :year, :integer
    field :country, :string
    field :formats, {:array, :string}, default: []
    field :label, :string
    field :catno, :string
    field :barcode, :string
    field :discogs_release_id, :string
    field :position, :integer
  end
end
