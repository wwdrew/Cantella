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
    belongs_to :release_group, SongOrbit.Catalogue.ReleaseGroup

    # Edition details, from the files' standard tags.
    field :label, :string
    field :catalog_number, :string
    field :barcode, :string
    field :media, :string
    field :country, :string

    # What the tags say about its Release Group.
    field :release_group_mbid, Ecto.UUID
    field :discogs_master_id, :string
    field :discogs_release_id, :string
    field :grouping_key, :string
    field :artwork_hash, :string
    field :artwork_checked_at, :utc_datetime

    # An Uncatalogued Release (SongOrbit.Catalogue.Uncatalogued).
    field :uncatalogued_kind, :string
    field :uncatalogued_note, :string
    belongs_to :uncatalogued_by, SongOrbit.Accounts.User
    field :uncatalogued_at, :utc_datetime
    field :uncatalogued_hint_dismissed, :boolean, default: false

    has_many :tracks, SongOrbit.Catalogue.Track

    # The types of Audio File present for this Release, best first
    # (SongOrbit.Library.FileType).
    field :file_types, {:array, :map}, virtual: true, default: []
    field :track_count, :integer, virtual: true

    timestamps(type: :utc_datetime)
  end
end
