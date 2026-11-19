defmodule Cantella.Repo.Migrations.FieldLocks do
  use Ecto.Migration

  # A field Cantella never suggests or changes (#150). Kept in the database
  # only, never in files.
  def change do
    create table(:field_locks, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :release_id, references(:releases, type: :binary_id, on_delete: :delete_all),
        null: false

      # Set for a Track's own field; nil for a Release field.
      add :track_id, references(:tracks, type: :binary_id, on_delete: :delete_all)
      add :field, :string, null: false
      # The value as shown when it was locked, to notice it changing.
      add :value, :text
      add :user_id, references(:users, type: :binary_id, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:field_locks, [:release_id, :field],
             where: "track_id IS NULL",
             name: :field_locks_release_field_index
           )

    create unique_index(:field_locks, [:track_id, :field],
             where: "track_id IS NOT NULL",
             name: :field_locks_track_field_index
           )
  end
end
