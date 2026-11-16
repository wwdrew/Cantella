defmodule SongOrbit.Repo.Migrations.DiscogsCollections do
  use Ecto.Migration

  def change do
    # A User's own Discogs account (#26): whose collection and wantlist to read.
    create table(:discogs_accounts, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :username, :string, null: false
      # Nil until the first fetch finishes.
      add :refreshed_at, :utc_datetime_usec
      # Why the last fetch read nothing: "private" or "not_found".
      add :problem, :string

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:discogs_accounts, [:user_id])

    # One row per Discogs release in the collection or wantlist, as last fetched.
    create table(:discogs_collection_items, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :account_id, references(:discogs_accounts, type: :binary_id, on_delete: :delete_all),
        null: false

      add :list, :string, null: false
      add :discogs_release_id, :string, null: false
      add :master_id, :string
      add :title, :string, null: false
      add :artist, :string
      add :year, :integer
      add :thumb, :text
      add :formats, :string
      add :digital, :boolean, default: false, null: false
      add :folders, {:array, :string}, default: [], null: false
      add :copies, :integer, default: 1, null: false
      add :notes, :text
      add :added_at, :utc_datetime

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:discogs_collection_items, [:account_id, :list, :discogs_release_id])
  end
end
