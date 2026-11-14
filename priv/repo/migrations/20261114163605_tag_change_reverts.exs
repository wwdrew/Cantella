defmodule SongOrbit.Repo.Migrations.TagChangeReverts do
  use Ecto.Migration

  def change do
    alter table(:tag_change_files) do
      # field => the file's value before this change (as edited, tuples as
      # lists), so the change can be undone field by field.
      add :previous, :map, null: false, default: %{}
      # For a restore: the Tag Snapshot the file goes back to.
      add :restore_snapshot_id,
          references(:tag_snapshots, type: :binary_id, on_delete: :nilify_all)
    end
  end
end
