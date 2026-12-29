defmodule Cantella.Library.Scans do
  @moduledoc false
  # Scanning Storage Roots and joining Possible Moves.

  import Ecto.Query

  alias Cantella.{Activity, Authorization, Repo}
  alias Cantella.Accounts.Scope

  alias Cantella.Library.{
    AudioFile,
    FileHistory,
    Roots,
    Scan,
    Scanner,
    ScanProblem,
    ScanWorker,
    StorageRoot
  }

  @scans_topic "scans"

  @drive_changed "Nothing was found, and the folder is on a different drive than last time. " <>
                   "A drive may not be mounted, so nothing was changed."

  @doc "Subscribes the caller to `{:scan, %Scan{}}` messages for every Scan."
  def subscribe_scans, do: Cantella.Events.subscribe(@scans_topic)

  @doc """
  Queues a Scan of a Storage Root. Returns `{:error, :already_scanning}` if
  one is already queued or running for it.
  """
  def start_scan(%Scope{} = scope, %StorageRoot{} = root) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      case Repo.get(StorageRoot, root.id) do
        %StorageRoot{detached_at: nil} = root -> enqueue_scan(root)
        _ -> {:error, :removed}
      end
    end
  end

  @doc """
  Starts a Scan of every Storage Root whose rescan interval has passed since
  its last Scan began (ADR-0004). Run every few minutes by `RescanScheduler`.
  """
  def start_due_scans(now \\ DateTime.utc_now()) do
    latest =
      Repo.all(
        from s in Scan,
          distinct: s.storage_root_id,
          order_by: [s.storage_root_id, desc: s.inserted_at],
          select: {s.storage_root_id, s.inserted_at}
      )
      |> Map.new()

    roots = Repo.all(from r in Roots.attached_roots(), where: not is_nil(r.rescan_interval))

    roots
    |> Enum.filter(fn root ->
      last = latest[root.id]
      is_nil(last) or DateTime.diff(now, last, :minute) >= root.rescan_interval
    end)
    |> Enum.each(&enqueue_scan/1)
  end

  def change_rescan_interval(%Scope{} = scope, %StorageRoot{} = root, attrs) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      root |> StorageRoot.rescan_changeset(attrs) |> Repo.update()
    end
  end

  @doc """
  Sets what a Storage Root holds (#132): `"lossless"`, `"lossy"` or
  `"any"`. Files already in it aren't moved; ones that don't belong are
  flagged.
  """
  def change_holds(%Scope{} = scope, %StorageRoot{} = root, attrs) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      root |> StorageRoot.holds_changeset(attrs) |> Repo.update()
    end
  end

  @doc false
  # A Scan Cantella starts itself, such as after a Conversion made Copies.
  def queue_scan(%StorageRoot{} = root), do: enqueue_scan(root)

  defp enqueue_scan(root) do
    result =
      Repo.transact(fn ->
        scan = Repo.insert!(%Scan{storage_root_id: root.id})

        job =
          ScanWorker.new(%{scan_id: scan.id, storage_root_id: root.id},
            meta: %{label: "Scanning #{root.name}"}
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

  @doc "Fails Scans left running by a previous run of the app."
  def fail_interrupted_scans(started_before) do
    Repo.update_all(
      from(s in Scan, where: s.status == :running and s.started_at < ^started_before),
      set: [
        status: :failed,
        error: "Interrupted because Cantella restarted",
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
        # The Storage Root was forgotten while the Scan was queued.
        :ok

      %Scan{storage_root: %StorageRoot{detached_at: %DateTime{}}} = scan ->
        update_scan(scan, status: :failed, error: "The Storage Root was removed")
        :ok

      scan ->
        started_at = DateTime.utc_now()
        scan = update_scan(scan, status: :running, started_at: started_at)

        case Scanner.walk(scan.storage_root.path, &on_progress.(&1, nil)) do
          {:ok, result} ->
            finish_walk(scan, result, started_at, on_progress)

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

  defp finish_walk(scan, result, started_at, on_progress) do
    # Removing the root mid-walk must not bring its files back.
    root = scan.storage_root
    device = device_id(root.path)

    cond do
      not Repo.exists?(from r in Roots.attached_roots(), where: r.id == ^scan.storage_root_id) ->
        update_scan(scan, status: :failed, error: "The Storage Root was removed")
        :ok

      drive_changed_and_empty?(root, device, result) ->
        error = @drive_changed
        update_scan(scan, status: :failed, error: error)
        {:error, error}

      true ->
        changes = record(scan, result, started_at, on_progress)
        update_scan(scan, [status: :completed] ++ changes)

        if device,
          do:
            Repo.update_all(from(r in StorageRoot, where: r.id == ^root.id),
              set: [device_id: device]
            )

        Cantella.Library.start_inspection(root)
        :ok
    end
  end

  # An unmounted share leaves an empty folder on a different drive. Nothing
  # is found there, so it's not treated as every file having been deleted.
  defp drive_changed_and_empty?(root, device, %{files: files}) do
    files == [] and not is_nil(root.device_id) and not is_nil(device) and device != root.device_id
  end

  defp device_id(path) do
    case File.stat(path) do
      {:ok, %File.Stat{major_device: major, minor_device: minor}} -> "#{major}:#{minor}"
      _ -> nil
    end
  end

  defp record(scan, %{files: files, problems: problems}, seen_at, on_progress) do
    root_id = scan.storage_root_id
    now = DateTime.utc_now(:second)
    before = count_files(root_id)

    total = length(files)

    # Saved in batches; the count is only for progress.
    _done =
      files
      |> Enum.map(fn file ->
        Map.merge(file, %{
          id: Ecto.UUID.generate(),
          storage_root_id: root_id,
          last_seen_at: seen_at,
          missing_since: nil,
          first_seen_at: seen_at,
          inserted_at: now,
          updated_at: now
        })
      end)
      |> Enum.chunk_every(1000)
      |> Enum.reduce(0, fn rows, done ->
        paths = Enum.map(rows, & &1.relative_path)

        found =
          Repo.all(
            from f in AudioFile,
              where:
                f.storage_root_id == ^root_id and f.relative_path in ^paths and
                  not is_nil(f.missing_since),
              select: {f.id, f.relative_path}
          )

        Repo.insert_all(AudioFile, rows,
          on_conflict: upsert_seen_file(),
          conflict_target: [:storage_root_id, :relative_path]
        )

        FileHistory.add_versions(:found, found)
        done = done + length(rows)
        on_progress.(done, total)
        done
      end)

    problems
    |> Enum.map(&%{id: Ecto.UUID.generate(), scan_id: scan.id, path: &1.path, reason: &1.reason})
    |> Enum.chunk_every(1000)
    |> Enum.each(&Repo.insert_all(ScanProblem, &1))

    # A file the walk found but couldn't use (not readable now) is still there.
    unusable = for %{directory?: false, path: path} <- problems, do: path

    {missing, gone} =
      if Enum.any?(problems, & &1.directory?),
        do: {0, []},
        else:
          Repo.update_all(
            from(f in AudioFile,
              where:
                f.storage_root_id == ^root_id and f.last_seen_at < ^seen_at and
                  is_nil(f.missing_since) and f.relative_path not in ^unusable,
              select: {f.id, f.relative_path}
            ),
            set: [missing_since: now, updated_at: now]
          )

    FileHistory.add_versions(:missing, gone)
    gone |> Enum.map(&elem(&1, 0)) |> join_moves()

    [
      files_seen: total,
      files_added: count_files(root_id) - before,
      files_missing: missing,
      problems_found: length(problems)
    ]
  end

  # Keeps the existing row (and its id), and forgets the file's details if it
  # changed on disk so they are read again.
  defp upsert_seen_file do
    from f in AudioFile,
      update: [
        set: [
          format: fragment("EXCLUDED.format"),
          size: fragment("EXCLUDED.size"),
          mtime: fragment("EXCLUDED.mtime"),
          last_seen_at: fragment("EXCLUDED.last_seen_at"),
          missing_since: nil,
          updated_at: fragment("EXCLUDED.updated_at"),
          inspected_at:
            fragment(
              "CASE WHEN ? = EXCLUDED.size AND ? = EXCLUDED.mtime THEN ? END",
              f.size,
              f.mtime,
              f.inspected_at
            )
        ]
      ]
  end

  # Files that went missing may already have been found elsewhere; their
  # new Storage Roots then need cataloguing again.
  defp join_moves(missing_ids) do
    missing_ids
    |> FileHistory.join_moves()
    |> Enum.map(& &1.storage_root_id)
    |> Enum.uniq()
    |> Enum.each(&(&1 |> Roots.get_storage_root() |> Cantella.Catalogue.start_cataloguing()))
  end

  @doc "The missing Audio Files `file` may have been moved from; empty unless it's a possible move."
  def moved_from_candidates(%AudioFile{} = file), do: FileHistory.moved_from_candidates(file)

  @doc """
  Records that `file`, a possible move, is the missing Audio File `old`
  moved: `old` keeps its identity and history at `file`'s place, and `file`
  is folded into it. For Editors.
  """
  def join_move(%Scope{} = scope, %AudioFile{} = file, %AudioFile{} = old) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      result =
        Repo.transact(fn ->
          if Enum.any?(FileHistory.moved_from_candidates(file), &(&1.id == old.id)),
            do: {:ok, FileHistory.take_over!(Repo.reload!(old), Repo.reload!(file))},
            else: {:error, :not_a_possible_move}
        end)

      with {:ok, old} <- result do
        old.storage_root_id
        |> Roots.get_storage_root()
        |> Cantella.Catalogue.start_cataloguing()

        {:ok, old}
      end
    end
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
    Cantella.Events.broadcast(@scans_topic, {:scan, scan})
    scan
  end

  @building_workers [
    {"Cantella.Library.ScanWorker", :scanning},
    {"Cantella.Library.InspectWorker", :reading},
    {"Cantella.Catalogue.CatalogueWorker", :cataloguing}
  ]

  @doc """
  What building the library is doing now, for the sidebar's pulse:
  `:scanning`, `:reading` or `:cataloguing` (the earliest step with work
  waiting), or nil.
  """
  def building_phase do
    workers = Enum.map(@building_workers, &elem(&1, 0))

    busy =
      Repo.all(
        from j in Oban.Job,
          where: j.state in ^~w(available scheduled executing retryable),
          where: j.worker in ^workers,
          distinct: true,
          select: j.worker
      )

    Enum.find_value(@building_workers, fn {worker, phase} -> if worker in busy, do: phase end)
  end
end
