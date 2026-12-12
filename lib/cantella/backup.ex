defmodule Cantella.Backup do
  @moduledoc """
  Backing up the database (#212), which holds everything an Editor has
  decided. Once a day `pg_dump` writes `cantella-<when>.dump` (its custom
  format, read back with `pg_restore`) into the Backup folder, and the
  newest few are kept. The dump holds passwords' hashes and integration
  keys, so only its owner can read it.

  The folder defaults to `backups` in Cantella's data folder; an Admin
  should choose one on another disk.
  """

  alias Cantella.{Activity, Authorization, Repo, Settings}
  alias Cantella.Accounts.Scope
  alias Cantella.Backup.Worker

  @default_keep 7
  # Needs attention when nothing has succeeded for this long.
  @stale_days 3

  @doc "Where backups go."
  def folder, do: Settings.get("backup_folder") || default_folder()

  def default_folder, do: Path.join(Application.fetch_env!(:cantella, :data_dir), "backups")

  @doc "How many backups are kept."
  def keep, do: Settings.get("backup_keep", @default_keep)

  @doc "Saves where backups go (blank for the default) and how many are kept."
  def configure(%Scope{} = scope, folder, keep) do
    folder = String.trim(folder || "")

    with :ok <- Authorization.authorize(scope, :manage_settings),
         :ok <- valid_folder(folder),
         :ok <- if(is_integer(keep) and keep in 1..365, do: :ok, else: {:error, :keep}) do
      Settings.put("backup_folder", if(folder != "", do: folder))
      Settings.put("backup_keep", keep)
      :ok
    end
  end

  defp valid_folder(""), do: :ok

  defp valid_folder(folder) do
    cond do
      Path.type(folder) != :absolute -> {:error, "Give the folder's full path, starting with /."}
      File.mkdir_p(folder) != :ok -> {:error, "Cantella can't make or write to that folder."}
      true -> writable(folder)
    end
  end

  defp writable(folder) do
    probe = Path.join(folder, ".cantella-write-test")

    case File.write(probe, "") do
      :ok -> File.rm(probe)
      _ -> {:error, "Cantella can't write to that folder."}
    end
  end

  @doc "\"Back up now\": queues one."
  def queue_now(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :manage_settings), do: queue()
  end

  defp queue do
    {:ok, _} = Oban.insert(Worker.new(%{}, meta: %{label: "Back up the database"}))
    :ok
  end

  @doc "Writes a backup now, then drops the oldest past how many are kept."
  def run do
    folder = folder()
    stamp = Calendar.strftime(DateTime.utc_now(), "%Y-%m-%d-%H%M%S")
    path = Path.join(folder, "cantella-#{stamp}.dump")
    partial = path <> ".partial"

    with :ok <- File.mkdir_p(folder),
         :ok <- File.write(partial, ""),
         :ok <- File.chmod(partial, 0o600),
         :ok <- dump(partial),
         :ok <- File.rename(partial, path) do
      Settings.put("backup_last_success", DateTime.to_iso8601(DateTime.utc_now(:second)))
      Settings.put("backup_last_error", nil)
      prune(folder)
      {:ok, path}
    else
      {:error, why} ->
        File.rm(partial)
        why = if is_atom(why), do: "the folder #{folder} can't be written (#{why})", else: why
        Settings.put("backup_last_error", why)
        {:error, why}
    end
  end

  defp dump(path) do
    config = Repo.config()

    args =
      ["--format=custom", "--no-password", "--file=#{path}"] ++
        for({flag, key} <- [host: :hostname, port: :port, username: :username], config[key]) do
          "--#{flag}=#{config[key]}"
        end ++ [config[:database]]

    program = Application.get_env(:cantella, :pg_dump) || System.find_executable("pg_dump")

    if program do
      case System.cmd(program, args,
             env: [{"PGPASSWORD", config[:password] || ""}],
             stderr_to_stdout: true
           ) do
        {_, 0} -> :ok
        {out, _} -> {:error, "pg_dump failed: #{out |> String.trim() |> String.slice(0, 300)}"}
      end
    else
      {:error, "pg_dump isn't installed"}
    end
  end

  # Only Cantella's own, by name; the names sort by when they were made.
  defp prune(folder) do
    folder
    |> backups()
    |> Enum.drop(keep())
    |> Enum.each(&File.rm(Path.join(folder, &1)))
  end

  defp backups(folder) do
    case File.ls(folder) do
      {:ok, names} ->
        names
        |> Enum.filter(&Regex.match?(~r/^cantella-\d{4}-\d{2}-\d{2}-\d{6}\.dump$/, &1))
        |> Enum.sort(:desc)

      _ ->
        []
    end
  end

  @doc "`%{folder, default?, keep, files, last_success, last_error}` for the settings page."
  def status do
    folder = folder()

    %{
      folder: folder,
      default?: folder == default_folder(),
      keep: keep(),
      files: backups(folder),
      last_success: last_success(),
      last_error: Settings.get("backup_last_error")
    }
  end

  defp last_success do
    with text when is_binary(text) <- Settings.get("backup_last_success"),
         {:ok, at, _} <- DateTime.from_iso8601(text) do
      at
    else
      _ -> nil
    end
  end

  @doc """
  Why Needs attention should mention backups, or nil: the last one failed,
  or none has succeeded lately on a library that's been going that long.
  """
  def attention do
    cond do
      error = Settings.get("backup_last_error") ->
        "The last backup failed: #{error}"

      stale?(last_success() || installed_at()) ->
        "No backup has succeeded for #{@stale_days} days or more."

      true ->
        nil
    end
  end

  defp stale?(nil), do: false
  defp stale?(at), do: DateTime.diff(DateTime.utc_now(), at, :day) >= @stale_days

  defp installed_at do
    case Repo.query!("select min(inserted_at) from users") do
      %{rows: [[%NaiveDateTime{} = at]]} -> DateTime.from_naive!(at, "Etc/UTC")
      %{rows: [[%DateTime{} = at]]} -> at
      _ -> nil
    end
  end

  @doc false
  def perform(job) do
    case run() do
      {:ok, _} -> :ok
      {:error, why} -> Activity.fail(job, why)
    end
  end
end
