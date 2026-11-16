defmodule SongOrbit.Repo.Migrations.KeptValuesEverySource do
  use Ecto.Migration

  # "Keep mine" covers a field for every source (#66, decision 4):
  # `source` is "*" and `theirs` holds each source's value ("discogs=NO").
  def change do
    execute(
      "UPDATE kept_values SET theirs = source || '=' || coalesce(theirs, ''), source = '*' WHERE source <> '*'",
      "UPDATE kept_values SET source = split_part(theirs, '=', 1), theirs = substr(theirs, strpos(theirs, '=') + 1) WHERE source = '*'"
    )
  end
end
