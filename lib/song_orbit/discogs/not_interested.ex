defmodule SongOrbit.Discogs.NotInterested do
  @moduledoc "A Discography item a User doesn't want counted against them."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "discogs_not_interested" do
    belongs_to :user, SongOrbit.Accounts.User
    field :item_type, :string
    field :discogs_id, :string

    timestamps(type: :utc_datetime_usec)
  end
end
