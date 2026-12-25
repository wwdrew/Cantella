defmodule Cantella.Repo.Migrations.AddPhotoByHandToArtistProfiles do
  use Ecto.Migration

  def change do
    alter table(:artist_profiles) do
      # The photo was chosen, replaced or removed by a person: looking the artist
      # up again leaves it alone.
      add :photo_by_hand, :boolean, null: false, default: false
    end
  end
end
