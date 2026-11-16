defmodule SongOrbit.MusicBrainz.VersionList do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # A release group's official releases, fetched for Completionist mode.
  schema "musicbrainz_version_lists" do
    field :release_group_mbid, :string
    field :refreshed_at, :utc_datetime

    has_many :versions, SongOrbit.MusicBrainz.Version,
      foreign_key: :list_id,
      preload_order: [asc: :position]

    timestamps(type: :utc_datetime)
  end
end
