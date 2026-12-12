defmodule Cantella.Export do
  @moduledoc """
  Taking what Cantella knows elsewhere (#211): a zip of everything held
  only in the database, each table as JSON and as CSV, and `library.csv`,
  one line per file. Audio, covers and rip logs are already ordinary files
  beside the music.

  Only what's listed here goes in, column by column, so passwords, API
  keys, sessions and download links can't. A new table stays out until
  it's added.
  """

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope

  @tables [
    {"artists", :all},
    {"artist_splits", :all},
    {"artist_split_members", :all},
    {"release_groups", :all},
    {"releases", :all},
    {"tracks", :all},
    {"recordings", :all},
    {"storage_roots", :all},
    {"audio_files", {:without, ~w(pictures)}},
    {"external_links", :all},
    {"field_locks", :all},
    {"kept_values", :all},
    {"release_group_choices", :all},
    {"discogs_matches", :all},
    {"wanted", :all},
    {"tag_changes", :all},
    {"tag_change_files", :all},
    {"audio_file_versions", :all},
    {"renames", :all},
    {"rename_files", :all},
    {"rip_logs", :all},
    {"rip_verifications", :all},
    {"smart_views", :all},
    {"quality_profiles", :all},
    {"release_profiles", :all},
    {"metadata_profiles", :all},
    {"users", {:only, ~w(id username role)}}
  ]

  @library """
  select s.name as storage_root, f.relative_path as path, a.name as album_artist,
         r.title as album, r.year, r.label, r.catalog_number, r.barcode,
         t.disc_number as disc, t.track_number as track, t.title,
         (select string_agg(l.source || ':' || l.external_id, ' ')
            from external_links l
           where l.subject_type = 'release' and l.subject_id = r.id and l.status = 'linked')
           as links,
         encode(f.audio_hash, 'hex') as audio_sha256
    from audio_files f
    join storage_roots s on s.id = f.storage_root_id
    left join tracks t on t.id = f.track_id
    left join releases r on r.id = t.release_id
    left join artists a on a.id = r.artist_id
   where f.missing_since is null and f.recycled_at is null
   order by s.name, f.relative_path
  """

  @readme """
  What Cantella knew, on %DATE%.

  library.csv   One line per file: its album, track, links and audio hash.
  json/         Every table, one JSON object per line. Exact values.
  csv/          The same tables for a spreadsheet. A value starting with
                = + or @ has a ' put before it, so it isn't run as a formula.

  IDs tie the tables together (tracks.release_id is releases.id, and so
  on). Binary values are hexadecimal. Passwords, API keys and download
  links are left out.

  Your music isn't in here: it's in your own folders, with standard tags,
  covers and rip logs beside it.
  """

  @doc "The tables that are exported."
  def tables, do: Enum.map(@tables, &elem(&1, 0))

  @doc "Writes the zip to a temporary file and returns its path; the caller removes it."
  def build(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      dir = Path.join(System.tmp_dir!(), "cantella-export-#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(dir, "json"))
      File.mkdir_p!(Path.join(dir, "csv"))

      try do
        {:ok, names} = Repo.transaction(fn -> write(dir) end, timeout: :infinity)
        date = Date.to_iso8601(Date.utc_today())
        File.write!(Path.join(dir, "README.txt"), String.replace(@readme, "%DATE%", date))
        zip = dir <> ".zip"

        {:ok, _} =
          :zip.create(
            String.to_charlist(zip),
            Enum.map(["README.txt" | names], &String.to_charlist/1),
            cwd: String.to_charlist(dir)
          )

        File.chmod!(zip, 0o600)
        {:ok, zip}
      after
        File.rm_rf(dir)
      end
    end
  end

  defp write(dir) do
    tables =
      Enum.flat_map(@tables, fn {table, pick} ->
        columns = columns(table, pick)
        select = "select #{Enum.map_join(columns, ", ", &quoted/1)} from #{table}"

        stream!(
          dir,
          "json/#{table}.json",
          "select row_to_json(t)::text || E'\\n' from (#{select}) t"
        )

        csv!(dir, "csv/#{table}.csv", select, columns)
        ["json/#{table}.json", "csv/#{table}.csv"]
      end)

    library = columns_of(@library)
    csv!(dir, "library.csv", @library, library)
    ["library.csv" | tables]
  end

  defp stream!(dir, name, sql) do
    File.open!(Path.join(dir, name), [:write, :binary], fn io ->
      Repo
      |> Ecto.Adapters.SQL.stream(sql, [], max_rows: 500)
      |> Enum.each(fn %{rows: rows} -> IO.binwrite(io, rows || []) end)
    end)
  end

  defp csv!(dir, name, select, columns) do
    safe =
      Enum.map_join(columns, ", ", fn column ->
        value = "t.#{quoted(column)}::text"

        "case when #{value} ~ '^[=+@]' then '''' || #{value} else #{value} end as #{quoted(column)}"
      end)

    File.open!(Path.join(dir, name), [:write, :binary], fn io ->
      Repo
      |> Ecto.Adapters.SQL.stream(
        "copy (select #{safe} from (#{select}) t) to stdout with (format csv, header)"
      )
      |> Enum.each(fn %{rows: rows} -> IO.binwrite(io, rows || []) end)
    end)
  end

  defp columns_of(sql), do: Repo.query!("select * from (#{sql}) t limit 0").columns

  defp columns(table, pick) do
    all = columns_of("select * from #{table}")

    case pick do
      :all -> all
      {:without, names} -> all -- names
      {:only, names} -> Enum.filter(all, &(&1 in names))
    end
  end

  defp quoted(column), do: ~s("#{column}")
end
