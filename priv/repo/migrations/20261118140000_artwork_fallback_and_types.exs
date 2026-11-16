defmodule SongOrbit.Repo.Migrations.ArtworkFallbackAndTypes do
  use Ecto.Migration

  def change do
    alter table(:artwork_sources) do
      # The edition's other images (back, booklet…), not downloaded:
      # [%{"types", "url"}]. Only the Cover Art Archive says which is which.
      add :extras, {:array, :map}, default: [], null: false
    end

    alter table(:artwork_checks) do
      # The album's usual cover, when there's no edition link (decision 7).
      add :album_cover, :map
      # The edition's other images of the types asked for, not in the folder yet.
      add :extras, {:array, :map}, default: [], null: false
    end
  end
end
