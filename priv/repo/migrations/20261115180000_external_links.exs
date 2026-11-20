defmodule Cantella.Repo.Migrations.ExternalLinks do
  use Ecto.Migration

  def change do
    # Links from catalogue entries (Artists, Releases, later Release Groups)
    # to their entries in an external source, kept whether linked, rejected
    # or in conflict, so a rejection is never undone by itself.
    create table(:external_links, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :subject_type, :string, null: false
      add :subject_id, :binary_id, null: false
      add :source, :string, null: false
      add :external_id, :string, null: false
      add :name, :string
      add :status, :string, null: false
      add :origin, :string, null: false
      add :user_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:external_links, [:subject_type, :subject_id, :source, :external_id])

    # One linked entry per source for Artists and Releases. A Release Group
    # may hold several MusicBrainz release-group links when sources join them.
    create unique_index(:external_links, [:subject_type, :subject_id, :source],
             where: "status = 'linked' AND subject_type <> 'release_group'",
             name: :external_links_one_linked
           )

    create index(:external_links, [:status])

    # One Discogs artist search per Artist, and what it found.
    create table(:discogs_searches, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :artist_id, references(:artists, type: :binary_id, on_delete: :delete_all), null: false
      add :query, :string, null: false
      add :searched_at, :utc_datetime_usec
      add :dismissed_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:discogs_searches, [:artist_id])

    create table(:discogs_candidates, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :search_id, references(:discogs_searches, type: :binary_id, on_delete: :delete_all),
        null: false

      add :discogs_id, :string, null: false
      add :name, :string, null: false
      add :profile, :text
      add :image_url, :text
      add :overlap, :integer, null: false, default: 0
      add :position, :integer, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create index(:discogs_candidates, [:search_id])
  end
end
