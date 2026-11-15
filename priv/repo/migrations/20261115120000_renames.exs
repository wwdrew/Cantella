defmodule SongOrbit.Repo.Migrations.Renames do
  use Ecto.Migration

  def change do
    create table(:renames, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :kind, :string, null: false
      add :summary, :string, null: false
      add :status, :string, null: false
      add :release_id, references(:releases, type: :binary_id, on_delete: :nilify_all)
      add :user_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :undo_of_id, references(:renames, type: :binary_id, on_delete: :nilify_all)
      add :details, :map, null: false, default: %{}
      timestamps(type: :utc_datetime_usec)
    end

    create index(:renames, [:release_id, :inserted_at])
    create index(:renames, [:status])

    create table(:rename_files, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :rename_id, references(:renames, type: :binary_id, on_delete: :delete_all), null: false

      add :storage_root_id, references(:storage_roots, type: :binary_id, on_delete: :delete_all),
        null: false

      # Nil for the other files that follow a folder's audio.
      add :audio_file_id, references(:audio_files, type: :binary_id, on_delete: :nilify_all)
      add :from_path, :text, null: false
      add :to_path, :text
      add :status, :string, null: false
      add :reason, :text
      timestamps(type: :utc_datetime_usec)
    end

    create index(:rename_files, [:rename_id])
    create index(:rename_files, [:audio_file_id])
  end
end
