defmodule Cantella.Catalogue.Release do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "releases" do
    field :title, :string
    # The album artist; "Various Artists" for compilations without one.
    belongs_to :artist, Cantella.Catalogue.Artist
    field :date, :string
    field :year, :integer
    field :compilation, :boolean, default: false
    field :musicbrainz_id, Ecto.UUID
    belongs_to :release_group, Cantella.Catalogue.ReleaseGroup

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

    # This Release's own Naming Pattern (Cantella.Naming); nil uses its
    # Storage Root's or the library's.
    field :naming_pattern, :string

    # The box set it's part of (Cantella.BoxSets).
    belongs_to :box_set, Cantella.BoxSets.BoxSet

    # Missing tracks an Editor said are all they have (Catalogue.MissingTracks).
    field :accepted_missing, {:array, :string}, default: []

    # An Uncatalogued Release (Cantella.Catalogue.Uncatalogued).
    field :uncatalogued_kind, :string
    field :uncatalogued_note, :string
    belongs_to :uncatalogued_by, Cantella.Accounts.User
    field :uncatalogued_at, :utc_datetime
    field :uncatalogued_hint_dismissed, :boolean, default: false

    has_many :tracks, Cantella.Catalogue.Track

    # The types of Audio File present for this Release, best first
    # (Cantella.Library.FileType).
    field :file_types, {:array, :map}, virtual: true, default: []
    # The sources it's linked to ("discogs", "musicbrainz"), where loaded.
    field :linked, {:array, :string}, virtual: true, default: []
    field :track_count, :integer, virtual: true
    # What naming its files needs from beyond it (Cantella.Naming.prepare/1).
    field :naming_facts, :map, virtual: true

    timestamps(type: :utc_datetime)
  end
end
