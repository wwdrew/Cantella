defmodule Cantella.Repo.Migrations.DiscoverSeen do
  use Ecto.Migration

  def change do
    # An album a User has seen in Discover → New (#156), by each source's key for it.
    create table(:discover_seen, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :item_type, :string, null: false
      add :item_id, :string, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:discover_seen, [:user_id, :item_type, :item_id])
  end
end
