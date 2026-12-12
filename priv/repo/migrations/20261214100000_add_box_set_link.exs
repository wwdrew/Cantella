defmodule Cantella.Repo.Migrations.AddBoxSetLink do
  use Ecto.Migration

  # The one Discogs or MusicBrainz release a box set is matched to.
  def change do
    alter table(:box_sets) do
      add :source, :string
      add :external_id, :string
      add :facts, :map
    end
  end
end
