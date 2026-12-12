defmodule Cantella.Repo.Migrations.AddBoxSets do
  use Ecto.Migration

  def change do
    create table(:box_sets, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :artist_id, references(:artists, type: :binary_id, on_delete: :nilify_all)
      add :name, :string, null: false
      add :catalog_number, :string
      # Where its albums live, relative to a Storage Root.
      add :folder, :text, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:box_sets, [:folder])

    # Folders a User said aren't a box.
    create table(:box_set_dismissals, primary_key: false) do
      add :folder, :text, primary_key: true
      timestamps(type: :utc_datetime, updated_at: false)
    end

    alter table(:releases) do
      add :box_set_id, references(:box_sets, type: :binary_id, on_delete: :nilify_all)
    end

    create index(:releases, [:box_set_id])
  end
end
