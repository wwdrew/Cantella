defmodule Cantella.Repo.Migrations.AddDeviceIdToStorageRoots do
  use Ecto.Migration

  def change do
    alter table(:storage_roots) do
      # Which drive the root's folder was on at its last good Scan, so a
      # drive that isn't mounted isn't mistaken for an empty library (#258).
      add :device_id, :string
    end
  end
end
