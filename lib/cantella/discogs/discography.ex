defmodule Cantella.Discogs.Discography do
  @moduledoc "A linked Artist's Discogs list as main artist, as last fetched."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "discogs_discographies" do
    belongs_to :artist, Cantella.Catalogue.Artist
    field :discogs_artist_id, :string
    # Nil until the first fetch finishes.
    field :refreshed_at, :utc_datetime_usec
    field :related_at, :utc_datetime_usec
    has_many :items, Cantella.Discogs.Item

    timestamps(type: :utc_datetime_usec)
  end
end
