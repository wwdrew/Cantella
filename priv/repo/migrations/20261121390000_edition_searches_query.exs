defmodule Cantella.Repo.Migrations.EditionSearchesQuery do
  use Ecto.Migration

  def change do
    alter table(:edition_searches) do
      add :query, :string
    end
  end
end
