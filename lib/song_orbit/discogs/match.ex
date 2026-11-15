defmodule SongOrbit.Discogs.Match do
  @moduledoc """
  An Editor's answer for a Release the checklist couldn't match: the
  Discography item it is, or nil `discogs_id` for "Not on Discogs".
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "discogs_matches" do
    belongs_to :release, SongOrbit.Catalogue.Release
    field :item_type, :string
    field :discogs_id, :string
    belongs_to :user, SongOrbit.Accounts.User

    timestamps(type: :utc_datetime_usec)
  end
end
