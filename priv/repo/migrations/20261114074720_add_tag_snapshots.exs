defmodule SongOrbit.Repo.Migrations.AddTagSnapshots do
  use Ecto.Migration

  def change do
    alter table(:audio_files) do
      add :file_hash, :binary
      add :audio_hash, :binary
      add :snapshot_error, :text
    end

    create index(:audio_files, [:audio_hash])

    create table(:tag_snapshots, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :audio_file_id, references(:audio_files, type: :binary_id, on_delete: :delete_all),
        null: false

      add :kind, :string, null: false
      add :container, :string, null: false
      add :file_size, :bigint, null: false
      add :file_hash, :binary, null: false
      add :audio_hash, :binary, null: false
      add :skeleton_hash, :binary, null: false
      add :skeleton_size, :bigint, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:tag_snapshots, [:audio_file_id])

    create unique_index(:tag_snapshots, [:audio_file_id],
             where: "kind = 'baseline'",
             name: :tag_snapshots_one_baseline_per_file
           )
  end
end
