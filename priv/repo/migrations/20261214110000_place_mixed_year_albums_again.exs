defmodule Cantella.Repo.Migrations.PlaceMixedYearAlbumsAgain do
  use Ecto.Migration

  # An album whose tracks carry each song's own year was split into one
  # Release per year. Its files are catalogued again on the next
  # cataloguing run. Only the database changes.
  def up do
    execute """
    WITH placed AS (
      SELECT f.id, f.storage_root_id, r.id AS release_id, r.artist_id, lower(r.title) AS title,
             regexp_replace(f.relative_path, '(/(cd|dis[ck]) *[0-9]+[^/]*)?/[^/]+$', '', 'i') AS folder
      FROM audio_files f
      JOIN tracks t ON t.id = f.track_id
      JOIN releases r ON r.id = t.release_id
      WHERE f.missing_since IS NULL AND r.grouping_key LIKE 'tags:%'
    ),
    split AS (
      SELECT storage_root_id, folder, artist_id, title FROM placed
      GROUP BY storage_root_id, folder, artist_id, title
      HAVING count(DISTINCT release_id) > 1
    )
    UPDATE audio_files SET catalogued_at = NULL
    WHERE id IN (
      SELECT placed.id FROM placed JOIN split USING (storage_root_id, folder, artist_id, title)
    )
    """
  end

  def down, do: :ok
end
