defmodule SongOrbit.Discogs.EditionCandidate do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # A Discogs release that may be a Release's edition, with which of the
  # Release's Edition details it agrees and disagrees with ("barcode",
  # "catalog_number", "label", "country", "year", "media", "tracks").
  schema "discogs_edition_candidates" do
    belongs_to :search, SongOrbit.Discogs.EditionSearch
    field :discogs_id, :string
    field :title, :string
    field :year, :integer
    field :country, :string
    field :formats, {:array, :string}, default: []
    field :labels, {:array, :string}, default: []
    field :catnos, {:array, :string}, default: []
    field :barcodes, {:array, :string}, default: []
    field :tracks, :integer
    field :thumb, :string
    field :agrees, {:array, :string}, default: []
    field :disagrees, {:array, :string}, default: []
    field :position, :integer

    # Why it was rejected before, if it was: :unlinked or :none_of_these.
    field :rejection, :any, virtual: true
  end
end
