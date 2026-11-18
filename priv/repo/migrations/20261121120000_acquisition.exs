defmodule Cantella.Repo.Migrations.Acquisition do
  use Ecto.Migration

  def change do
    # Prowlarr's indexers as last read from it, with Cantella's own backing
    # off of ones that fail (#119).
    create table(:acquisition_indexers, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :prowlarr_id, :integer, null: false
      add :name, :text, null: false
      add :protocol, :text, null: false
      add :priority, :integer, null: false, default: 25
      add :enabled, :boolean, null: false, default: true
      # Whether it searches by artist and album, or only by words.
      add :music_search, :boolean, null: false, default: false
      add :categories, {:array, :integer}, null: false, default: []
      add :failures, :integer, null: false, default: 0
      add :failing_since, :utc_datetime_usec
      add :backoff_until, :utc_datetime_usec
      add :last_error, :text
      add :seen_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:acquisition_indexers, [:prowlarr_id])

    create table(:download_clients, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :kind, :text, null: false
      add :name, :text, null: false
      add :url, :text, null: false
      add :username, :text
      add :password, :text
      add :api_key, :text
      add :category, :text, null: false, default: "cantella"
      add :priority, :integer, null: false, default: 1
      add :enabled, :boolean, null: false, default: true
      add :path_mappings, :map, null: false, default: fragment("'[]'::jsonb")
      # The last health check: nil problems when all is well.
      add :checked_at, :utc_datetime_usec
      add :version, :text
      add :problems, {:array, :text}, null: false, default: []

      timestamps(type: :utc_datetime_usec)
    end

    create table(:downloads, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :download_client_id,
          references(:download_clients, type: :binary_id, on_delete: :nilify_all)

      # The client's own name for it: a torrent's info hash, a SABnzbd nzo_id.
      add :client_ref, :text, null: false
      add :title, :text, null: false
      add :protocol, :text, null: false
      add :indexer, :text
      add :indexer_id, references(:acquisition_indexers, type: :binary_id, on_delete: :nilify_all)
      add :guid, :text
      add :info_url, :text
      add :size, :bigint

      # What it was grabbed for: a Discography entry, perhaps one edition.
      add :artist_id, references(:artists, type: :binary_id, on_delete: :nilify_all)
      add :target_source, :text
      add :target_type, :text
      add :target_id, :text
      add :target_title, :text
      add :edition_type, :text
      add :edition_id, :text
      add :edition_title, :text

      add :status, :text, null: false
      add :progress, :float, null: false, default: 0.0
      add :size_left, :bigint
      add :eta_seconds, :integer
      add :client_status, :text
      # Where the client says the files are, and where Cantella sees them.
      add :remote_path, :text
      add :local_path, :text
      add :error, :text

      add :grabbed_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :completed_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:downloads, [:status])
    create unique_index(:downloads, [:download_client_id, :client_ref])
  end
end
