defmodule Cantella.Repo.Migrations.CreateArtistProfiles do
  use Ecto.Migration

  def change do
    create table(:artist_profiles) do
      add :artist_id, references(:artists, on_delete: :delete_all), null: false
      # The MusicBrainz artist the answer came through, so a new link is looked up again.
      add :musicbrainz_id, :string
      add :wikidata_id, :string
      add :photo_hash, :string
      add :photo_source, :string
      add :photo_credit, :text
      add :photo_license, :string
      add :photo_page_url, :text
      add :summary, :text
      add :summary_url, :text
      add :facts, :map, null: false, default: %{}
      add :checked_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:artist_profiles, [:artist_id])
  end
end
