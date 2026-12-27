defmodule Cantella.Repo.Migrations.CreateBoxAlbumNumbers do
  use Ecto.Migration

  def change do
    # What an Editor has confirmed about one album in a box set: its own
    # catalogue number, or that it has none. Anything not confirmed is read
    # from the album's tags or suggested from its own MusicBrainz or Discogs
    # release, and never stored here.
    create table(:box_album_numbers, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :box_set_id, references(:box_sets, type: :binary_id, on_delete: :delete_all),
        null: false

      add :release_id, references(:releases, type: :binary_id, on_delete: :delete_all),
        null: false

      add :catalog_number, :string
      add :user_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:box_album_numbers, [:release_id])
    create index(:box_album_numbers, [:box_set_id])
  end
end
