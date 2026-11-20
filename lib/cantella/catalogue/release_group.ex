defmodule Cantella.Catalogue.ReleaseGroup do
  @moduledoc """
  An album, EP or single across all of its editions. A Release Group may be
  listed in the Discography (with External Links to the sources) even when
  the library holds none of its Releases.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "release_groups" do
    field :title, :string
    belongs_to :artist, Cantella.Catalogue.Artist
    field :year, :integer
    field :kind, Ecto.Enum, values: Cantella.Discogs.Item.kinds()
    field :thumb, :string
    field :official, :boolean
    # Currently in a source Discography.
    field :listed, :boolean, default: false
    field :first_seen_at, :utc_datetime_usec

    has_many :releases, Cantella.Catalogue.Release

    timestamps(type: :utc_datetime)
  end
end
