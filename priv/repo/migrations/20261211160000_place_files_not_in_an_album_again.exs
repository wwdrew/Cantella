defmodule Cantella.Repo.Migrations.PlaceFilesNotInAnAlbumAgain do
  use Ecto.Migration

  # Files with no album tag were placed in no album. A disc image's cue
  # sheet now places it (#206), so they're catalogued again on the next
  # cataloguing run. Only the database changes.
  def up do
    execute """
    UPDATE audio_files SET catalogued_at = NULL
    WHERE track_id IS NULL AND catalogued_at IS NOT NULL
      AND inspection_error IS NULL AND missing_since IS NULL
    """
  end

  def down, do: :ok
end
