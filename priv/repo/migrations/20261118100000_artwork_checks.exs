defmodule SongOrbit.Repo.Migrations.ArtworkChecks do
  use Ecto.Migration

  def change do
    # An image as SongOrbit measured it, once per distinct image: its size
    # and a perceptual hash, so the same picture at another size or quality
    # can be recognised.
    create table(:artwork_images, primary_key: false) do
      add :sha256, :string, primary_key: true
      add :width, :integer
      add :height, :integer
      add :phash, :bigint

      timestamps(type: :utc_datetime, updated_at: false)
    end

    # What a Release's art looks like, folder by folder, and what's wrong
    # with it (#64).
    create table(:artwork_checks, primary_key: false) do
      add :release_id, references(:releases, on_delete: :delete_all), primary_key: true
      add :folders, {:array, :map}, default: [], null: false
      add :problems, {:array, :string}, default: [], null: false
      # The short side of the largest copy of the cover, for the Small warning.
      add :largest, :integer
      # Identifies the art as checked; Keep mine holds while it's unchanged.
      add :signature, :string
      # The folder images' names, sizes and times, to notice them changing.
      add :listing, :string
      add :stale, :boolean, default: true, null: false
      add :checked_at, :utc_datetime
      add :kept_signature, :string
      add :kept_by_id, references(:users, on_delete: :nilify_all)
      add :kept_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:artwork_checks, [:stale])
  end
end
