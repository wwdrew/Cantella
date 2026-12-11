defmodule Cantella.Repo.Migrations.EditionCandidateAlbum do
  use Ecto.Migration

  def change do
    # What a candidate says of its album (release group), so an Editor can
    # pick the album when its editions span more than one.
    alter table(:edition_candidates) do
      add :album, :map, null: false, default: %{}
    end
  end
end
