defmodule Cantella.Repo.Migrations.EditionCandidatesTracklist do
  use Ecto.Migration

  def change do
    alter table(:edition_candidates) do
      add :tracklist, {:array, :map}, null: false, default: []
    end
  end
end
