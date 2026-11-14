defmodule SongOrbit.Repo.Migrations.UnwrittenTagChanges do
  use Ecto.Migration

  def change do
    alter table(:tag_change_files) do
      # field => the value as edited (tuples as lists), for showing the edit
      # in the catalogue while the file doesn't have it yet.
      add :changes, :map, null: false, default: %{}
    end

    # A file that couldn't take its change, for whatever reason, now holds
    # an Unwritten Tag Change.
    execute "UPDATE tag_change_files SET status = 'unwritten' WHERE status IN ('skipped', 'failed')",
            ""

    create index(:tag_change_files, [:status])
  end
end
