defmodule SongOrbit.Repo.Migrations.MusicbrainzDiscographies do
  use Ecto.Migration

  def change do
    # A linked Artist's official MusicBrainz release groups, as last fetched.
    create table(:musicbrainz_discographies, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :artist_id, references(:artists, type: :binary_id, on_delete: :delete_all), null: false
      add :musicbrainz_artist_id, :string, null: false
      add :refreshed_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:musicbrainz_discographies, [:artist_id])

    create table(:musicbrainz_items, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :discography_id,
          references(:musicbrainz_discographies, type: :binary_id, on_delete: :delete_all),
          null: false

      add :mbid, :string, null: false
      add :title, :string, null: false
      add :year, :integer
      add :kind, :string
      # The Discogs Master MusicBrainz links it to, if any.
      add :discogs_master_id, :string

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:musicbrainz_items, [:discography_id, :mbid])
  end
end
