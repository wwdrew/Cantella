defmodule SongOrbit.Repo.Migrations.CreateStorageRoots do
  use Ecto.Migration

  def change do
    create table(:storage_roots) do
      add :name, :string, null: false
      add :path, :text, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:storage_roots, [:path])
    create unique_index(:storage_roots, [:name])
  end
end
