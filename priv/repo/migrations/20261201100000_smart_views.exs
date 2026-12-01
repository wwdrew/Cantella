defmodule Cantella.Repo.Migrations.SmartViews do
  use Ecto.Migration

  def change do
    # A user's saved Albums search and filters, reopened by name.
    create table(:smart_views, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :params, :map, null: false, default: %{}

      timestamps(type: :utc_datetime)
    end

    create unique_index(:smart_views, [:user_id, :name])
  end
end
