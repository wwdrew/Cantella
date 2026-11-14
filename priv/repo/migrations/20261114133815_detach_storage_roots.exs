defmodule SongOrbit.Repo.Migrations.DetachStorageRoots do
  use Ecto.Migration

  def change do
    # Removing a Storage Root detaches it, keeping its files' history. Its
    # path stays taken, so adding the folder again re-attaches it; its name
    # is freed for another root.
    alter table(:storage_roots) do
      add :detached_at, :utc_datetime
    end

    drop unique_index(:storage_roots, [:name])
    create unique_index(:storage_roots, [:name], where: "detached_at IS NULL")
  end
end
