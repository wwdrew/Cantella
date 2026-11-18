defmodule Cantella.Repo.Migrations.AddArtist do
  use Ecto.Migration

  def change do
    # An Artist added from Discogs or MusicBrainz (#122), with nothing in
    # the library yet: kept though nothing refers to it.
    alter table(:artists) do
      add :added_at, :utc_datetime
      add :added_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
    end

    # A download imported as it is can be marked an Uncatalogued Release.
    alter table(:downloads) do
      add :uncatalogued_kind, :text
    end
  end
end
