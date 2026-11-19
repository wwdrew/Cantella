defmodule Cantella.Repo.Migrations.RelatedArtists do
  use Ecto.Migration

  def change do
    # Artists related to one in the library (#156), as each source has them.
    create table(:related_artists, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :artist_id, references(:artists, type: :binary_id, on_delete: :delete_all), null: false
      add :source, :string, null: false
      add :relation, :string, null: false
      add :name, :string, null: false
      add :discogs_id, :string
      add :mbid, :string

      timestamps(type: :utc_datetime_usec)
    end

    create index(:related_artists, [:artist_id, :source])

    # When each list's related artists were last fetched.
    alter table(:discogs_discographies), do: add(:related_at, :utc_datetime_usec)
    alter table(:musicbrainz_discographies), do: add(:related_at, :utc_datetime_usec)

    # An artist a User isn't interested in, by name, so it goes from every source at once.
    create table(:discover_dismissed_artists, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :name_key, :string, null: false
      add :name, :string, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:discover_dismissed_artists, [:user_id, :name_key])
  end
end
