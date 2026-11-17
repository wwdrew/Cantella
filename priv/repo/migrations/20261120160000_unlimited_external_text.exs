defmodule SongOrbit.Repo.Migrations.UnlimitedExternalText do
  use Ecto.Migration

  # Anything from tags, paths, rip logs, Discogs or MusicBrainz can run
  # past 255 characters (box sets, long joined artist credits, deep
  # folders, thumbnail URLs), so it's stored as text, as the catalogue's
  # own titles and names already are. Enums and SongOrbit's own short
  # keys stay as they are.
  @columns [
    conversion_files: [:relative_path, :source_signature],
    discogs_candidates: [:name],
    discogs_collection_items: [:title, :artist, :formats],
    discogs_items: [:title],
    discogs_searches: [:query],
    discogs_versions: [:catno, :country, :label, :thumb, :title],
    edition_candidates: [:country, :thumb, :title],
    external_links: [:name],
    fingerprints: [:error],
    kept_values: [:ours, :theirs],
    musicbrainz_items: [:title],
    musicbrainz_versions: [:barcode, :catno, :country, :label, :title],
    release_groups: [:title],
    releases: [:barcode, :catalog_number, :country, :label, :media],
    renames: [:summary],
    rip_logs: [:drive, :gap_handling, :ripped_at, :unplaced, :version],
    rip_verifications: [:reason],
    tag_change_files: [:error],
    tag_changes: [:summary]
  ]

  @arrays [
    artwork_checks: [:problems],
    discogs_collection_items: [:folders],
    discogs_versions: [:formats],
    edition_candidates: [:agrees, :barcodes, :catnos, :disagrees, :formats, :labels],
    musicbrainz_versions: [:formats],
    rip_logs: [:problems]
  ]

  def change do
    for {table, columns} <- @columns do
      alter table(table) do
        for column <- columns, do: modify(column, :text, from: :string)
      end
    end

    for {table, columns} <- @arrays do
      alter table(table) do
        for column <- columns, do: modify(column, {:array, :text}, from: {:array, :string})
      end
    end
  end
end
