defmodule Cantella.ArtistProfiles.Profile do
  @moduledoc """
  What outside sources say about an Artist: a photo, a short summary and a
  few facts. Kept in the database only; no file is touched.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "artist_profiles" do
    belongs_to :artist, Cantella.Catalogue.Artist
    field :musicbrainz_id, :string
    field :wikidata_id, :string
    field :photo_hash, :string
    field :photo_source, :string
    field :photo_credit, :string
    field :photo_license, :string
    field :photo_page_url, :string
    field :photo_by_hand, :boolean, default: false
    field :summary, :string
    field :summary_url, :string
    field :facts, :map, default: %{}
    field :checked_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end
end
