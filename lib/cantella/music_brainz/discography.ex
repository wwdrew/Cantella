defmodule Cantella.MusicBrainz.Discography do
  @moduledoc "A linked Artist's official MusicBrainz release groups, as last fetched."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "musicbrainz_discographies" do
    belongs_to :artist, Cantella.Catalogue.Artist
    field :musicbrainz_artist_id, :string
    # Nil until the first fetch finishes.
    field :refreshed_at, :utc_datetime_usec
    field :related_at, :utc_datetime_usec
    has_many :items, Cantella.MusicBrainz.Item

    timestamps(type: :utc_datetime_usec)
  end
end
