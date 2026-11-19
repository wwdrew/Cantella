defmodule Cantella.Repo.Migrations.ReleaseDetails do
  use Ecto.Migration

  def change do
    # A version's details as its source has them (#169), for its page:
    # "discogs:123" or "musicbrainz:…". Fetched when first looked at.
    create table(:release_details, primary_key: false) do
      add :key, :string, primary_key: true
      add :data, :map, null: false
      timestamps(type: :utc_datetime_usec)
    end
  end
end
