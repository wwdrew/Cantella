defmodule SongOrbit.Repo.Migrations.ArtistTagChanges do
  use Ecto.Migration

  def change do
    # An Artist edit renames the Artist it was made on once its files are
    # written; `details` holds %{"name" => new name}.
    alter table(:tag_changes) do
      add :artist_id, references(:artists, type: :binary_id, on_delete: :nilify_all)
      add :details, :map, null: false, default: %{}
    end
  end
end
