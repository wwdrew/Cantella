defmodule SongOrbit.Repo.Migrations.Musicbrainz do
  use Ecto.Migration

  def change do
    # Edition searches serve every source, not only Discogs.
    rename table(:discogs_edition_searches), to: table(:edition_searches)
    rename table(:discogs_edition_candidates), to: table(:edition_candidates)
    rename table(:edition_candidates), :discogs_id, to: :external_id

    alter table(:edition_searches) do
      add :source, :string, null: false, default: "discogs"
    end

    drop unique_index(:edition_searches, [:release_id],
           name: :discogs_edition_searches_release_id_index
         )

    create unique_index(:edition_searches, [:release_id, :source])

    # "Keep mine" covers a field for every source: `theirs` holds each
    # source's value ("discogs=NO").
    execute(
      "UPDATE kept_values SET theirs = source || '=' || coalesce(theirs, ''), source = '*'",
      "UPDATE kept_values SET source = split_part(theirs, '=', 1), theirs = substr(theirs, strpos(theirs, '=') + 1)"
    )
  end
end
