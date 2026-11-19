defmodule Cantella.Discover.RelatedArtist do
  @moduledoc """
  An artist related to one in the library, as one source has it:
  `relation` is what they are to it (`"member"`, `"member_of"`, `"alias"`,
  `"subgroup"`, `"collaborator"`, or `"similar"`).
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "related_artists" do
    belongs_to :artist, Cantella.Catalogue.Artist
    field :source, :string
    field :relation, :string
    field :name, :string
    field :discogs_id, :string
    field :mbid, :string

    timestamps(type: :utc_datetime_usec)
  end
end
