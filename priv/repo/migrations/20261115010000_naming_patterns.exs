defmodule SongOrbit.Repo.Migrations.NamingPatterns do
  use Ecto.Migration

  def change do
    # Library-wide settings, one row per key.
    create table(:settings, primary_key: false) do
      add :key, :string, primary_key: true
      add :value, :map, null: false
      timestamps(type: :utc_datetime)
    end

    # A Storage Root's own Naming Pattern; nil uses the library's.
    alter table(:storage_roots) do
      add :naming_pattern, :text
    end
  end
end
