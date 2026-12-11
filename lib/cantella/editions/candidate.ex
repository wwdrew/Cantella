defmodule Cantella.Editions.Candidate do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # A source's release that may be a Release's edition, with which of the
  # Release's Edition details it agrees and disagrees with ("barcode",
  # "catalog_number", "label", "country", "year", "media", "tracks",
  # "tracklist", "recordings").
  schema "edition_candidates" do
    belongs_to :search, Cantella.Editions.Search
    field :external_id, :string
    field :title, :string
    field :year, :integer
    field :country, :string
    field :formats, {:array, :string}, default: []
    field :labels, {:array, :string}, default: []
    field :catnos, {:array, :string}, default: []
    field :barcodes, {:array, :string}, default: []
    field :tracks, :integer
    # Discogs (or other) track rows: disc, number, title, optional duration_ms.
    field :tracklist, {:array, :map}, default: []
    field :thumb, :string
    field :agrees, {:array, :string}, default: []
    field :disagrees, {:array, :string}, default: []
    field :position, :integer
    # Album-level facts of the release group it belongs to, when known.
    field :album, :map, default: %{}

    # Why it was rejected before, if it was: :unlinked or :none_of_these.
    field :rejection, :any, virtual: true
  end
end
