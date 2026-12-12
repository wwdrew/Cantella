defmodule Cantella.BoxSets.BoxSet do
  @moduledoc "One boxed product holding several albums. See `Cantella.BoxSets`."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "box_sets" do
    belongs_to :artist, Cantella.Catalogue.Artist
    field :name, :string
    field :catalog_number, :string
    # Where its albums live, relative to a Storage Root.
    field :folder, :string
    # The release it's matched to, "discogs" or "musicbrainz", and what
    # that says of it, its track list included.
    field :source, :string
    field :external_id, :string
    field :facts, :map

    has_many :releases, Cantella.Catalogue.Release
    timestamps(type: :utc_datetime)
  end
end
