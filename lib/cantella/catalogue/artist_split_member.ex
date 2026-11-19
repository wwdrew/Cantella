defmodule Cantella.Catalogue.ArtistSplitMember do
  @moduledoc "One of the artists a split credit is made of, in order."
  use Ecto.Schema

  @primary_key false
  @foreign_key_type :binary_id

  schema "artist_split_members" do
    belongs_to :split, Cantella.Catalogue.ArtistSplit, references: :artist_id
    belongs_to :member, Cantella.Catalogue.Artist
    field :position, :integer
  end
end
