defmodule SongOrbit.Repo.Migrations.RecatalogueForFolderCredits do
  use Ecto.Migration

  # Albums without an album artist are now credited by their folder, so
  # every Audio File is catalogued again after the next Scan.
  def up, do: execute("UPDATE audio_files SET catalogued_at = NULL")
  def down, do: :ok
end
