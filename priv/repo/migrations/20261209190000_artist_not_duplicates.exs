defmodule Cantella.Repo.Migrations.ArtistNotDuplicates do
  use Ecto.Migration

  def change do
    # Names an Editor said belong to different Artists, so they stop being
    # flagged as possible duplicates.
    create table(:artist_not_duplicates, primary_key: false) do
      add :name_key, :string, primary_key: true
      timestamps(type: :utc_datetime, updated_at: false)
    end
  end
end
