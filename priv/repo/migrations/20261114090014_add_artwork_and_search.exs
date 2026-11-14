defmodule SongOrbit.Repo.Migrations.AddArtworkAndSearch do
  use Ecto.Migration

  def change do
    alter table(:releases) do
      # Hash of the stored cover in the data directory; null if none found.
      add :artwork_hash, :text
      # Cleared when the Release's files change, so its art is looked for again.
      add :artwork_checked_at, :utc_datetime
    end

    execute "CREATE EXTENSION IF NOT EXISTS pg_trgm", ""

    execute "CREATE INDEX artists_name_trgm ON artists USING gin (name gin_trgm_ops)",
            "DROP INDEX artists_name_trgm"

    execute "CREATE INDEX releases_title_trgm ON releases USING gin (title gin_trgm_ops)",
            "DROP INDEX releases_title_trgm"

    execute "CREATE INDEX tracks_title_trgm ON tracks USING gin (title gin_trgm_ops)",
            "DROP INDEX tracks_title_trgm"
  end
end
