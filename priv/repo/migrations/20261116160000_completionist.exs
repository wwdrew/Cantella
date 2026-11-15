defmodule SongOrbit.Repo.Migrations.Completionist do
  use Ecto.Migration

  def change do
    # A User's Completionist setting for the library, an Artist or a
    # Discogs Master; no row means Inherit.
    create table(:completionist_settings, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      # "library", "artist" (an Artist's id) or "master" (a Discogs Master id).
      add :level, :string, null: false
      add :subject, :string, null: false, default: ""
      add :on, :boolean, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:completionist_settings, [:user_id, :level, :subject])

    # Every version of a Discogs Master, fetched for Masters someone
    # tracks as a Completionist.
    create table(:discogs_version_lists, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :master_id, :string, null: false
      add :refreshed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:discogs_version_lists, [:master_id])

    create table(:discogs_versions, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :list_id, references(:discogs_version_lists, type: :binary_id, on_delete: :delete_all),
        null: false

      add :discogs_id, :string, null: false
      add :title, :string
      add :year, :integer
      add :country, :string
      add :formats, {:array, :string}, default: []
      add :label, :string
      add :catno, :string
      add :thumb, :string
      add :position, :integer, null: false
    end

    create unique_index(:discogs_versions, [:list_id, :discogs_id])
  end
end
