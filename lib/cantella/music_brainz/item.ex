defmodule Cantella.MusicBrainz.Item do
  @moduledoc """
  One MusicBrainz release group in a Discography, with the Discogs Master
  MusicBrainz links it to, which joins the two lists.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "musicbrainz_items" do
    belongs_to :discography, Cantella.MusicBrainz.Discography
    field :mbid, :string
    field :title, :string
    field :year, :integer
    field :kind, Ecto.Enum, values: Cantella.Discogs.Item.kinds()
    field :discogs_master_id, :string

    timestamps(type: :utc_datetime_usec)
  end
end
