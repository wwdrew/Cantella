defmodule Cantella.Repo.Migrations.AcquisitionImport do
  use Ecto.Migration

  def change do
    # Importing a finished Download (#120): what's in it, what it was
    # matched to, why it waits for an Editor, and where it went.
    alter table(:downloads) do
      add :files, {:array, :map}, null: false, default: []
      add :match, :map
      add :problems, {:array, :text}, null: false, default: []
      add :storage_root_id, references(:storage_roots, type: :binary_id, on_delete: :nilify_all)
      add :release_id, references(:releases, type: :binary_id, on_delete: :nilify_all)
      add :tag_change_id, references(:tag_changes, type: :binary_id, on_delete: :nilify_all)
      add :decided_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :imported_at, :utc_datetime_usec
      # When Cantella took it out of the Download Client after seeding.
      add :cleared_at, :utc_datetime_usec
    end
  end
end
