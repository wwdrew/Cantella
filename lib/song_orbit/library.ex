defmodule SongOrbit.Library do
  @moduledoc """
  The managed music library: Storage Roots and the Audio Files in them.
  """

  import Ecto.Query

  alias SongOrbit.{Activity, Authorization, Repo}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Library.{AudioFile, Scan, Scanner, ScanProblem, ScanWorker}
  alias SongOrbit.Library.{StorageCheck, StorageRoot}

  @pubsub SongOrbit.PubSub
  @scans_topic "scans"

  ## Storage Roots

  def list_storage_roots(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok, Repo.all(from r in StorageRoot, order_by: r.name)}
    end
  end

  def get_storage_root!(id), do: Repo.get!(StorageRoot, id)
  def get_storage_root(id), do: Repo.get(StorageRoot, id)

  def change_storage_root(root \\ %StorageRoot{}, attrs \\ %{}),
    do: StorageRoot.create_changeset(root, attrs)

  @doc """
  Adds a Storage Root. The directory must be readable; a read-only one is
  allowed (see `check_storage_root/1`). Roots may not overlap, or files would
  be managed twice.
  """
  def create_storage_root(%Scope{} = scope, attrs) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      changeset =
        %StorageRoot{}
        |> StorageRoot.create_changeset(attrs)
        |> validate_readable()
        |> validate_no_overlap()

      Repo.insert(changeset)
    end
  end

  def rename_storage_root(%Scope{} = scope, %StorageRoot{} = root, attrs) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      root |> StorageRoot.rename_changeset(attrs) |> Repo.update()
    end
  end

  @doc "Stops managing a Storage Root. Never touches files on disk."
  def delete_storage_root(%Scope{} = scope, %StorageRoot{} = root) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      Repo.delete(root)
    end
  end

  @doc "What SongOrbit can currently do in this Storage Root. Touches the filesystem."
  def check_storage_root(%StorageRoot{path: path}), do: StorageCheck.check(path)

  @doc """
  The visible subdirectories of `path`, for picking a Storage Root without
  typing it. Touches the filesystem, so callers on network mounts should run
  it off their own process.
  """
  def list_directories(%Scope{} = scope, path) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots),
         path = Path.expand(path),
         {:ok, entries} <- File.ls(path) do
      dirs =
        entries
        |> Enum.reject(&String.starts_with?(&1, "."))
        |> Enum.filter(&File.dir?(Path.join(path, &1)))
        |> Enum.sort_by(&String.downcase/1)

      {:ok, dirs}
    end
  end

  ## Scans

  @doc "Subscribes the caller to `{:scan, %Scan{}}` messages for every Scan."
  def subscribe_scans, do: Phoenix.PubSub.subscribe(@pubsub, @scans_topic)

  @doc """
  Queues a Scan of a Storage Root. Returns `{:error, :already_scanning}` if
  one is already queued or running for it.
  """
  def start_scan(%Scope{} = scope, %StorageRoot{} = root) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      result =
        Repo.transact(fn ->
          scan = Repo.insert!(%Scan{storage_root_id: root.id})

          job =
            ScanWorker.new(%{scan_id: scan.id, storage_root_id: root.id},
              meta: %{label: "Scan #{root.name}"}
            )

          case Oban.insert(job) do
            {:ok, %Oban.Job{conflict?: true}} -> {:error, :already_scanning}
            {:ok, _job} -> {:ok, scan}
            {:error, _} = error -> error
          end
        end)

      with {:ok, scan} <- result do
        Activity.broadcast_change()
        {:ok, broadcast(scan)}
      end
    end
  end

  @doc "Fails Scans left running by a previous run of the app."
  def fail_interrupted_scans(started_before) do
    Repo.update_all(
      from(s in Scan, where: s.status == :running and s.started_at < ^started_before),
      set: [
        status: :failed,
        error: "Interrupted because SongOrbit restarted",
        finished_at: DateTime.utc_now(:second)
      ]
    )
  end

  @doc "The most recent Scan of each Storage Root, keyed by Storage Root id."
  def latest_scans(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      scans =
        Repo.all(
          from s in Scan,
            distinct: s.storage_root_id,
            order_by: [s.storage_root_id, desc: s.inserted_at]
        )

      {:ok, Map.new(scans, &{&1.storage_root_id, &1})}
    end
  end

  def list_scan_problems(%Scope{} = scope, %Scan{id: scan_id}, limit \\ 200) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok,
       Repo.all(
         from p in ScanProblem, where: p.scan_id == ^scan_id, order_by: p.path, limit: ^limit
       )}
    end
  end

  @doc """
  Walks the Scan's Storage Root and records what it finds. Called by
  `ScanWorker`; safe to repeat, since files are matched on their path.

  Files not found are only marked missing when the whole tree was readable,
  so an unreadable folder never makes its contents look deleted.
  """
  def perform_scan(scan_id, on_progress \\ fn _done, _total -> :ok end) do
    case Repo.get(Scan, scan_id) |> Repo.preload(:storage_root) do
      nil ->
        # The Storage Root was removed while the Scan was queued.
        :ok

      scan ->
        started_at = DateTime.utc_now()
        scan = update_scan(scan, status: :running, started_at: started_at)

        case Scanner.walk(scan.storage_root.path, &on_progress.(&1, nil)) do
          {:ok, result} ->
            changes = record(scan, result, started_at, on_progress)
            update_scan(scan, [status: :completed] ++ changes)
            :ok

          {:error, reason} ->
            error = Scanner.describe(reason)
            update_scan(scan, status: :failed, error: error)
            {:error, error}
        end
    end
  rescue
    exception ->
      if scan = Repo.get(Scan, scan_id),
        do: update_scan(scan, status: :failed, error: Exception.message(exception))

      reraise exception, __STACKTRACE__
  end

  defp record(scan, %{files: files, problems: problems}, seen_at, on_progress) do
    root_id = scan.storage_root_id
    now = DateTime.utc_now(:second)
    before = count_files(root_id)

    total = length(files)

    files
    |> Enum.map(fn file ->
      Map.merge(file, %{
        id: Ecto.UUID.generate(),
        storage_root_id: root_id,
        last_seen_at: seen_at,
        missing_since: nil,
        inserted_at: now,
        updated_at: now
      })
    end)
    |> Enum.chunk_every(1000)
    |> Enum.reduce(0, fn rows, done ->
      Repo.insert_all(AudioFile, rows,
        on_conflict:
          {:replace, [:format, :size, :mtime, :last_seen_at, :missing_since, :updated_at]},
        conflict_target: [:storage_root_id, :relative_path]
      )

      done = done + length(rows)
      on_progress.(done, total)
      done
    end)

    problems
    |> Enum.map(&%{id: Ecto.UUID.generate(), scan_id: scan.id, path: &1.path, reason: &1.reason})
    |> Enum.chunk_every(1000)
    |> Enum.each(&Repo.insert_all(ScanProblem, &1))

    {missing, _} =
      if Enum.any?(problems, & &1.directory?),
        do: {0, nil},
        else:
          Repo.update_all(
            from(f in AudioFile,
              where:
                f.storage_root_id == ^root_id and f.last_seen_at < ^seen_at and
                  is_nil(f.missing_since)
            ),
            set: [missing_since: now, updated_at: now]
          )

    [
      files_seen: total,
      files_added: count_files(root_id) - before,
      files_missing: missing,
      problems_found: length(problems)
    ]
  end

  defp count_files(root_id),
    do: Repo.aggregate(from(f in AudioFile, where: f.storage_root_id == ^root_id), :count)

  defp update_scan(scan, changes) do
    changes =
      if changes[:status] in [:completed, :failed],
        do: Keyword.put(changes, :finished_at, DateTime.utc_now(:second)),
        else: changes

    scan |> Ecto.Changeset.change(changes) |> Repo.update!() |> broadcast()
  end

  defp broadcast(%Scan{} = scan) do
    Phoenix.PubSub.broadcast(@pubsub, @scans_topic, {:scan, scan})
    scan
  end

  ## Audio Files

  @doc "A page of Audio Files across all Storage Roots, by root then path."
  def list_audio_files(%Scope{} = scope, opts \\ []) do
    per_page = Keyword.get(opts, :per_page, 50)

    with :ok <- Authorization.authorize(scope, :view_library) do
      total = Repo.aggregate(AudioFile, :count)
      total_pages = max(div(total + per_page - 1, per_page), 1)
      page = opts |> Keyword.get(:page, 1) |> max(1) |> min(total_pages)

      entries =
        Repo.all(
          from f in AudioFile,
            join: r in assoc(f, :storage_root),
            order_by: [r.name, f.relative_path],
            offset: ^((page - 1) * per_page),
            limit: ^per_page,
            preload: [storage_root: r]
        )

      {:ok, %{entries: entries, page: page, total_pages: total_pages, total: total}}
    end
  end

  defp validate_readable(%{valid?: false} = changeset), do: changeset

  defp validate_readable(changeset) do
    case StorageCheck.check(Ecto.Changeset.get_field(changeset, :path)) do
      %{status: :unavailable, reason: reason} ->
        Ecto.Changeset.add_error(changeset, :path, reason)

      _ ->
        changeset
    end
  end

  defp validate_no_overlap(%{valid?: false} = changeset), do: changeset

  defp validate_no_overlap(changeset) do
    path = Ecto.Changeset.get_field(changeset, :path)

    clash =
      Repo.one(
        from r in StorageRoot,
          where:
            r.path != ^path and
              (fragment("starts_with(?, ? || '/')", ^path, r.path) or
                 fragment("starts_with(?, ? || '/')", r.path, ^path)),
          limit: 1
      )

    if clash,
      do:
        Ecto.Changeset.add_error(changeset, :path, "overlaps the Storage Root \"#{clash.name}\""),
      else: changeset
  end
end
