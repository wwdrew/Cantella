defmodule SongOrbit.Repo.Migrations.Conversions do
  use Ecto.Migration

  def change do
    # One approved Conversion of a Release's files into a Storage Root (#37).
    create table(:conversions, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :release_id, references(:releases, type: :binary_id, on_delete: :nilify_all)

      add :storage_root_id, references(:storage_roots, type: :binary_id, on_delete: :delete_all),
        null: false

      add :format, :string, null: false
      # The AAC encoder and the quality settings used, as they were.
      add :encoder, :string
      add :settings, :map, null: false, default: %{}
      add :status, :string, null: false
      add :finished_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:conversions, [:release_id])

    # Each Copy a Conversion makes: its original, where it goes, how, and
    # the Audio File it became once scanned.
    create table(:conversion_files, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :conversion_id, references(:conversions, type: :binary_id, on_delete: :delete_all),
        null: false

      add :original_file_id, references(:audio_files, type: :binary_id, on_delete: :nilify_all)
      add :audio_file_id, references(:audio_files, type: :binary_id, on_delete: :nilify_all)

      add :storage_root_id, references(:storage_roots, type: :binary_id, on_delete: :delete_all),
        null: false

      add :relative_path, :string, null: false
      # "convert", or "copy" for a lossy original or one already in the format.
      add :action, :string, null: false
      add :status, :string, null: false
      add :error, :text
      add :done_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:conversion_files, [:conversion_id])
    create index(:conversion_files, [:original_file_id])
    create index(:conversion_files, [:audio_file_id])
    create index(:conversion_files, [:storage_root_id, :relative_path])
  end
end
