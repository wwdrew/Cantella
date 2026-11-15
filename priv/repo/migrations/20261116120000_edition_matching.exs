defmodule SongOrbit.Repo.Migrations.EditionMatching do
  use Ecto.Migration

  def change do
    # Looking for a Release's edition on Discogs from its Edition details.
    create table(:discogs_edition_searches, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :release_id, references(:releases, type: :binary_id, on_delete: :delete_all),
        null: false

      add :searched_at, :utc_datetime
      # "linked", "waiting" (for an Editor) or "none" (nothing found).
      add :outcome, :string
      add :dismissed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:discogs_edition_searches, [:release_id])

    create table(:discogs_edition_candidates, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :search_id,
          references(:discogs_edition_searches, type: :binary_id, on_delete: :delete_all),
          null: false

      add :discogs_id, :string, null: false
      add :title, :string
      add :year, :integer
      add :country, :string
      add :formats, {:array, :string}, default: []
      add :labels, {:array, :string}, default: []
      add :catnos, {:array, :string}, default: []
      add :barcodes, {:array, :string}, default: []
      add :tracks, :integer
      add :thumb, :string
      add :agrees, {:array, :string}, default: []
      add :disagrees, {:array, :string}, default: []
      add :position, :integer, null: false
    end

    create index(:discogs_edition_candidates, [:search_id])
  end
end
