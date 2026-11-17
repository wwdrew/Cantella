defmodule SongOrbit.Repo.Migrations.CopySources do
  use Ecto.Migration

  def change do
    # What a Copy's original was when the Copy was made (#37), to tell when
    # it's out of date; and whether it was made again over an earlier Copy.
    alter table(:conversion_files) do
      add :source_signature, :string
      add :source_audio_hash, :binary
      add :replaces, :boolean, default: false, null: false
    end
  end
end
