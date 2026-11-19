defmodule Cantella.Catalogue.ArtistSplit do
  @moduledoc """
  What's been decided about an Artist whose name looks like a collaboration
  (#177): `:split` into the artists in `members`, `:whole` (a real artist
  with "&" in their name), or `:unsure`, left for an Editor with the
  `parts` that were found. `source` says how: `"tags"`, `"musicbrainz"` or
  `"user"`.
  """
  use Ecto.Schema

  @primary_key {:artist_id, :binary_id, autogenerate: false}
  @foreign_key_type :binary_id

  schema "artist_splits" do
    belongs_to :artist, Cantella.Catalogue.Artist, define_field: false
    field :status, Ecto.Enum, values: [:split, :whole, :unsure]
    field :source, :string
    field :parts, {:array, :string}, default: []
    belongs_to :user, Cantella.Accounts.User

    has_many :split_members, Cantella.Catalogue.ArtistSplitMember,
      foreign_key: :split_id,
      references: :artist_id,
      preload_order: [asc: :position]

    has_many :members, through: [:split_members, :member]

    timestamps(type: :utc_datetime_usec)
  end
end
