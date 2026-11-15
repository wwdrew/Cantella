defmodule SongOrbit.Discogs.VersionList do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # A Discogs Master's versions, as last fetched.
  schema "discogs_version_lists" do
    field :master_id, :string
    field :refreshed_at, :utc_datetime

    has_many :versions, SongOrbit.Discogs.Version,
      foreign_key: :list_id,
      preload_order: [asc: :position]

    timestamps(type: :utc_datetime)
  end
end
