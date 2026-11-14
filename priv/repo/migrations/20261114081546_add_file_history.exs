defmodule SongOrbit.Repo.Migrations.AddFileHistory do
  use Ecto.Migration

  def change do
    # Minutes between scheduled Scans; null means never.
    alter table(:storage_roots) do
      add :rescan_interval, :integer, default: 360
    end

    alter table(:audio_files) do
      add :audio_changed_at, :utc_datetime
    end

    create table(:audio_file_versions, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :audio_file_id, references(:audio_files, type: :binary_id, on_delete: :delete_all),
        null: false

      add :kind, :string, null: false
      add :relative_path, :text, null: false
      add :details, :map, null: false, default: %{}

      add :tag_snapshot_id,
          references(:tag_snapshots, type: :binary_id, on_delete: :nilify_all)

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:audio_file_versions, [:audio_file_id, :inserted_at])
  end
end
