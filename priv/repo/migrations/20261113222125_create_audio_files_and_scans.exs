defmodule SongOrbit.Repo.Migrations.CreateAudioFilesAndScans do
  use Ecto.Migration

  def change do
    create table(:audio_files) do
      add :storage_root_id, references(:storage_roots, on_delete: :delete_all), null: false
      add :relative_path, :text, null: false
      add :format, :string, null: false
      add :size, :bigint, null: false
      add :mtime, :utc_datetime, null: false
      add :last_seen_at, :utc_datetime_usec, null: false
      add :missing_since, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:audio_files, [:storage_root_id, :relative_path])

    create table(:scans) do
      add :storage_root_id, references(:storage_roots, on_delete: :delete_all), null: false
      add :status, :string, null: false, default: "queued"
      add :started_at, :utc_datetime_usec
      add :finished_at, :utc_datetime
      add :files_seen, :integer, null: false, default: 0
      add :files_added, :integer, null: false, default: 0
      add :files_missing, :integer, null: false, default: 0
      add :problems_found, :integer, null: false, default: 0
      add :error, :text

      timestamps(type: :utc_datetime)
    end

    create index(:scans, [:storage_root_id, :inserted_at])

    create table(:scan_problems) do
      add :scan_id, references(:scans, on_delete: :delete_all), null: false
      add :path, :text, null: false
      add :reason, :text, null: false
    end

    create index(:scan_problems, [:scan_id])
  end
end
