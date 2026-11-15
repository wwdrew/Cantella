defmodule SongOrbit.Repo.Migrations.Discographies do
  use Ecto.Migration

  def change do
    # What a link learned, e.g. a Discogs release's Master.
    alter table(:external_links) do
      add :details, :map, null: false, default: %{}
    end

    # A linked Artist's Discogs list as main artist, cached.
    create table(:discogs_discographies, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :artist_id, references(:artists, type: :binary_id, on_delete: :delete_all), null: false
      add :discogs_artist_id, :string, null: false
      add :refreshed_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:discogs_discographies, [:artist_id])

    create table(:discogs_items, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :discography_id,
          references(:discogs_discographies, type: :binary_id, on_delete: :delete_all),
          null: false

      add :item_type, :string, null: false
      add :discogs_id, :string, null: false
      add :title, :string, null: false
      add :year, :integer
      add :thumb, :text
      add :main_release_id, :string
      add :kind, :string
      add :official, :boolean
      add :classified_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:discogs_items, [:discography_id, :item_type, :discogs_id])

    # An Editor's answer for a Release the checklist couldn't match.
    create table(:discogs_matches, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :release_id, references(:releases, type: :binary_id, on_delete: :delete_all),
        null: false

      add :item_type, :string
      add :discogs_id, :string
      add :user_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:discogs_matches, [:release_id])

    create table(:discogs_not_interested, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :item_type, :string, null: false
      add :discogs_id, :string, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:discogs_not_interested, [:user_id, :item_type, :discogs_id])
  end
end
