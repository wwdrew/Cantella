defmodule SongOrbit.Discogs.Account do
  @moduledoc "A User's own Discogs username, whose collection and wantlist are read."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "discogs_accounts" do
    belongs_to :user, SongOrbit.Accounts.User
    field :username, :string
    # Nil until the first fetch finishes.
    field :refreshed_at, :utc_datetime_usec
    # Why the last fetch read nothing: "private" or "not_found".
    field :problem, :string
    has_many :items, SongOrbit.Discogs.CollectionItem

    timestamps(type: :utc_datetime_usec)
  end
end
