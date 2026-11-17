defmodule Cantella.Repo.Migrations.RenameObanWorkers do
  use Ecto.Migration

  # The project was called SongOrbit (#107): jobs queued before the rename
  # name workers that no longer exist.
  def up do
    execute """
    UPDATE oban_jobs SET worker = 'Cantella.' || substr(worker, length('SongOrbit.') + 1)
    WHERE worker LIKE 'SongOrbit.%'
    """
  end

  def down do
    execute """
    UPDATE oban_jobs SET worker = 'SongOrbit.' || substr(worker, length('Cantella.') + 1)
    WHERE worker LIKE 'Cantella.%'
    """
  end
end
