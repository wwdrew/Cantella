defmodule SongOrbit.Repo.Migrations.ArtworkSources do
  use Ecto.Migration

  def change do
    # The front cover a Release's linked edition has on the Cover Art
    # Archive or Discogs, fetched when needed (#64, slice 3).
    create table(:artwork_sources, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :release_id, references(:releases, on_delete: :delete_all), null: false
      # "musicbrainz" (the Cover Art Archive) or "discogs".
      add :source, :string, null: false
      add :external_id, :string, null: false
      # [%{"sha256", "width", "height", "url"}]: the front cover, if it has one.
      add :images, {:array, :map}, default: [], null: false
      add :fetched_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:artwork_sources, [:release_id, :source])

    alter table(:artwork_checks) do
      # The edition's front cover, and whether the Release's art shows another picture.
      add :edition, :map
      add :edition_linked, :boolean, default: false, null: false
      add :edition_differs, :boolean, default: false, null: false
    end
  end
end
