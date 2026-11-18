defmodule Cantella.Catalogue.Artist do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "artists" do
    field :name, :string
    field :sort_name, :string
    field :name_key, :string
    field :musicbrainz_id, Ecto.UUID
    # Added from Discogs or MusicBrainz (#122) rather than found in files.
    field :added_at, :utc_datetime
    belongs_to :added_by, Cantella.Accounts.User

    has_many :releases, Cantella.Catalogue.Release

    timestamps(type: :utc_datetime)
  end
end
