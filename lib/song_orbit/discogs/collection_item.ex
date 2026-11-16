defmodule SongOrbit.Discogs.CollectionItem do
  @moduledoc """
  A Discogs release in a User's collection or wantlist (`list`), as last
  fetched. Copies of one release in the collection are one item.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "discogs_collection_items" do
    belongs_to :account, SongOrbit.Discogs.Account
    field :list, :string
    field :discogs_release_id, :string
    field :master_id, :string
    field :title, :string
    field :artist, :string
    field :year, :integer
    field :thumb, :string
    # As Discogs words them: "Vinyl, LP, Album".
    field :formats, :string
    # A download ("File"): there's nothing to rip.
    field :digital, :boolean, default: false
    field :folders, {:array, :string}, default: []
    field :copies, :integer, default: 1
    # The wantlist's own notes.
    field :notes, :string
    field :added_at, :utc_datetime

    timestamps(type: :utc_datetime_usec)
  end
end
