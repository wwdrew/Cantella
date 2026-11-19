defmodule Cantella.Repo.Migrations.Tracklists do
  use Ecto.Migration

  def change do
    # The tracks of an album from a source, for albums not in the library
    # (#169), keyed by the source's id: "discogs:release:123" or
    # "musicbrainz:release-group:…". Fetched once, when first looked at.
    create table(:tracklists, primary_key: false) do
      add :key, :string, primary_key: true
      add :tracks, {:array, :map}, null: false, default: []
      timestamps(type: :utc_datetime_usec)
    end
  end
end
