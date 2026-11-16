defmodule SongOrbit.Repo.Migrations.MusicbrainzVersions do
  use Ecto.Migration

  def change do
    # The official releases of a MusicBrainz release group some User
    # tracks in Completionist mode, as last fetched.
    create table(:musicbrainz_version_lists, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :release_group_mbid, :string, null: false
      add :refreshed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:musicbrainz_version_lists, [:release_group_mbid])

    create table(:musicbrainz_versions, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :list_id,
          references(:musicbrainz_version_lists, type: :binary_id, on_delete: :delete_all),
          null: false

      add :mbid, :string, null: false
      add :title, :string
      add :year, :integer
      add :country, :string
      add :formats, {:array, :string}, default: []
      add :label, :string
      add :catno, :string
      add :barcode, :string
      # The Discogs release MusicBrainz links it to, if any.
      add :discogs_release_id, :string
      add :position, :integer, null: false
    end

    create index(:musicbrainz_versions, [:list_id])
  end
end
