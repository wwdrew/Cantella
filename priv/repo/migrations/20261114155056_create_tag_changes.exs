defmodule SongOrbit.Repo.Migrations.CreateTagChanges do
  use Ecto.Migration

  def change do
    # One approved edit to embedded tags across a set of Audio Files.
    create table(:tag_changes, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :kind, :string, null: false
      add :summary, :string, null: false
      add :status, :string, null: false, default: "pending"
      add :release_id, references(:releases, type: :binary_id, on_delete: :nilify_all)
      add :user_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create index(:tag_changes, [:release_id])
    create index(:tag_changes, [:inserted_at])

    # What the change does to each file, and what happened.
    create table(:tag_change_files, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :tag_change_id, references(:tag_changes, type: :binary_id, on_delete: :delete_all),
        null: false

      add :audio_file_id, references(:audio_files, type: :binary_id, on_delete: :delete_all),
        null: false

      add :tag_format, :string, null: false
      # field => %{"old" => value, "new" => value}
      add :fields, :map, null: false
      # what the tag writer is sent: %{"set" => %{key => [values]}, "delete" => [keys]}
      add :instructions, :map, null: false
      add :status, :string, null: false, default: "pending"
      add :error, :string

      add :before_snapshot_id,
          references(:tag_snapshots, type: :binary_id, on_delete: :nilify_all)

      add :after_snapshot_id, references(:tag_snapshots, type: :binary_id, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create index(:tag_change_files, [:tag_change_id])
    create index(:tag_change_files, [:audio_file_id])
  end
end
