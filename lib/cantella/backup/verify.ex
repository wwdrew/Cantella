defmodule Cantella.Backup.Verify do
  @moduledoc """
  The restore drill (F-02): proves a backup can really be restored.

  `run/1` restores a dump into a throwaway database beside the live one,
  asks it which Tag Snapshots it holds, and checks that each one's stored
  skeleton is in the data folder with the right size and still matches its
  hash. The scratch database is always dropped. Nothing in the live
  database or the data folder changes.

  A Tag Snapshot is only half in the database; the other half is the
  skeleton in the data folder. A restore that has one without the other
  can't put a file's tags back, which is why both are checked.
  """

  alias Cantella.Repo
  alias Cantella.TagSnapshots.SkeletonStore

  # How many problems a report lists; the count is always exact.
  @listed 20

  @type report :: %{
          audio_files: non_neg_integer(),
          snapshots: non_neg_integer(),
          skeletons: non_neg_integer(),
          problems: [String.t()],
          problem_count: non_neg_integer()
        }

  @doc """
  Restores the dump at `path` and checks it. `{:ok, report}` when every Tag
  Snapshot resolves, `{:error, report}` when some don't, and
  `{:error, message}` when the drill couldn't be carried out at all.
  """
  @spec run(String.t()) :: {:ok, report} | {:error, report | String.t()}
  def run(path) do
    name = "cantella_verify_#{System.unique_integer([:positive])}_#{:rand.uniform(99_999)}"

    with :ok <- readable(path),
         :ok <- create(name) do
      try do
        with :ok <- restore(path, name), do: check(name)
      after
        drop(name)
      end
    end
  end

  @doc """
  Checks `{skeleton_hash, skeleton_size}` rows against the data folder.
  """
  @spec check_skeletons([{binary(), integer()}]) :: [String.t()]
  def check_skeletons(rows) do
    rows
    |> Enum.uniq()
    |> Enum.flat_map(fn {hash, size} ->
      short = hash |> Base.encode16(case: :lower) |> binary_part(0, 12)

      case File.stat(SkeletonStore.path(hash)) do
        {:error, :enoent} ->
          ["Tag Snapshot #{short} has no stored skeleton"]

        {:error, reason} ->
          ["Tag Snapshot #{short}'s skeleton can't be read (#{reason})"]

        {:ok, %{size: actual}} when actual != size ->
          ["Tag Snapshot #{short}'s skeleton is #{actual} bytes, not #{size}"]

        {:ok, _} ->
          case SkeletonStore.fetch(hash) do
            {:ok, _} -> []
            {:error, why} -> ["Tag Snapshot #{short}: #{why}"]
          end
      end
    end)
  end

  @doc "Turns what was found into a report."
  @spec report(non_neg_integer(), non_neg_integer(), [{binary(), integer()}]) :: report
  def report(audio_files, snapshots, rows) do
    problems = check_skeletons(rows) |> missing_folder_first(snapshots)

    %{
      audio_files: audio_files,
      snapshots: snapshots,
      skeletons: rows |> Enum.uniq() |> length(),
      problems: Enum.take(problems, @listed),
      problem_count: length(problems)
    }
  end

  # When nothing is there at all, the data folder wasn't restored: say so
  # once, in plain words, instead of listing every skeleton.
  defp missing_folder_first(problems, snapshots) do
    if snapshots > 0 and not File.dir?(SkeletonStore.root()) do
      [
        "The data folder has no skeletons (#{SkeletonStore.root()} is missing). " <>
          "Restore the data volume from its backup too; Tag Snapshots need both."
      ]
    else
      problems
    end
  end

  defp readable(path) do
    case File.stat(path) do
      {:ok, %{type: :regular, size: size}} when size > 0 -> :ok
      {:ok, _} -> {:error, "#{path} isn't a backup file"}
      {:error, reason} -> {:error, "Can't read #{path} (#{reason})"}
    end
  end

  defp create(name) do
    case admin("CREATE DATABASE #{name}") do
      {:ok, _} ->
        :ok

      {:error, error} ->
        {:error,
         "Can't make a scratch database to restore into (#{Exception.message(error) |> String.slice(0, 200)}). " <>
           "The database user needs permission to create databases."}
    end
  end

  defp drop(name), do: admin("DROP DATABASE IF EXISTS #{name} WITH (FORCE)")

  # One statement on its own connection to the server's maintenance
  # database: CREATE and DROP DATABASE can't run in a transaction.
  defp admin(sql) do
    case connect("postgres") do
      {:ok, conn} ->
        try do
          Postgrex.query(conn, sql, [])
        after
          GenServer.stop(conn)
        end

      {:error, _} = error ->
        error
    end
  end

  defp connect(database) do
    config =
      Repo.config()
      |> Keyword.take([:hostname, :port, :username, :password, :ssl, :ssl_opts, :socket_dir])
      |> Keyword.merge(database: database, pool_size: 1)

    Postgrex.start_link(config)
  end

  defp restore(path, name) do
    config = Repo.config()

    args =
      ["--no-password", "--no-owner", "--no-privileges", "--exit-on-error", "--dbname=#{name}"] ++
        for({flag, key} <- [host: :hostname, port: :port, username: :username], config[key]) do
          "--#{flag}=#{config[key]}"
        end ++ [path]

    program = Application.get_env(:cantella, :pg_restore) || System.find_executable("pg_restore")

    if program do
      case System.cmd(program, args,
             env: [{"PGPASSWORD", config[:password] || ""}],
             stderr_to_stdout: true
           ) do
        {_, 0} ->
          :ok

        {out, _} ->
          {:error, "The backup didn't restore: #{out |> String.trim() |> String.slice(0, 300)}"}
      end
    else
      {:error, "pg_restore isn't installed"}
    end
  end

  defp check(name) do
    {:ok, conn} = connect(name)

    try do
      with {:ok, audio_files} <- count(conn, "audio_files"),
           {:ok, snapshots} <- count(conn, "tag_snapshots"),
           {:ok, %{rows: rows}} <-
             Postgrex.query(conn, "SELECT skeleton_hash, skeleton_size FROM tag_snapshots", []) do
        case report(audio_files, snapshots, Enum.map(rows, &List.to_tuple/1)) do
          %{problem_count: 0} = report -> {:ok, report}
          report -> {:error, report}
        end
      else
        {:error, error} ->
          {:error,
           "The restored backup doesn't look like Cantella's database (#{Exception.message(error) |> String.slice(0, 160)})."}
      end
    after
      GenServer.stop(conn)
    end
  end

  defp count(conn, table) do
    with {:ok, %{rows: [[n]]}} <- Postgrex.query(conn, "SELECT count(*) FROM #{table}", []),
         do: {:ok, n}
  end
end
