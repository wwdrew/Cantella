defmodule SongOrbit.Library do
  @moduledoc """
  The managed music library: Storage Roots and the Audio Files in them.
  """

  import Ecto.Query
  require Logger

  alias SongOrbit.{Activity, Authorization, Repo, TagSnapshots}
  alias SongOrbit.Accounts.Scope

  alias SongOrbit.Library.{
    AudioFile,
    FileHistory,
    InspectWorker,
    Scan,
    Scanner,
    ScanProblem,
    ScanWorker
  }

  alias SongOrbit.Media.{FFprobe, Mutagen}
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
  Logs a warning for each Storage Root the app can't read or write, naming
  the user it runs as. Run at startup, so a wrong PUID/PGID or NFS export
  shows up in the container log straight away.
  """
  def report_storage_access do
    user = running_as()

    Repo.all(from r in StorageRoot, order_by: r.name)
    |> Enum.map(&{&1, check_storage_root(&1)})
    |> Enum.reject(fn {_root, check} -> check.status == :ok end)
    |> Enum.map(fn {root, %{status: status, reason: reason}} ->
      Logger.warning(
        "Storage Root \"#{root.name}\" (#{root.path}): #{reason}. Running as #{user}."
      )

      {root, status}
    end)
  end

  defp running_as do
    with {uid, 0} <- System.cmd("id", ["-u"]), {gid, 0} <- System.cmd("id", ["-g"]) do
      "user #{String.trim(uid)}, group #{String.trim(gid)}"
    else
      _ -> "an unknown user"
    end
  end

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
      enqueue_scan(root)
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

    roots = Repo.all(from r in StorageRoot, where: not is_nil(r.rescan_interval))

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

  defp enqueue_scan(root) do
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
            start_inspection(scan.storage_root)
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

    {missing, gone} =
      if Enum.any?(problems, & &1.directory?),
        do: {0, []},
        else:
          Repo.update_all(
            from(f in AudioFile,
              where:
                f.storage_root_id == ^root_id and f.last_seen_at < ^seen_at and
                  is_nil(f.missing_since),
              select: {f.id, f.relative_path}
            ),
            set: [missing_since: now, updated_at: now]
          )

    FileHistory.add_versions(:missing, gone)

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

  ## Reading file details

  @doc "Queues reading technical info and tags for files in the root that need it."
  def start_inspection(%StorageRoot{} = root) do
    {:ok, _job} =
      %{storage_root_id: root.id}
      |> InspectWorker.new(meta: %{label: "Read file details · #{root.name}"})
      |> Oban.insert()

    Activity.broadcast_change()
    :ok
  end

  @doc """
  Reads technical info (ffprobe) and tags (mutagen) for every present file
  in the root that hasn't been read since it last changed, and hashes it.
  What changed since the last read is recorded by `FileHistory`. Queues
  updating the catalogue afterwards.

  Never writes to the files. A file that can't be read gets an
  `inspection_error` or `snapshot_error`, not a failed job.
  """
  def perform_inspection(root_id, on_progress \\ fn _done, _total -> :ok end) do
    case Repo.get(StorageRoot, root_id) do
      nil ->
        :ok

      root ->
        ids =
          Repo.all(
            from f in AudioFile,
              where:
                f.storage_root_id == ^root_id and is_nil(f.missing_since) and
                  (is_nil(f.inspected_at) or
                     (is_nil(f.audio_hash) and is_nil(f.snapshot_error))),
              order_by: f.relative_path,
              select: f.id
          )

        total = length(ids)
        on_progress.(0, total)

        ids
        |> Enum.chunk_every(50)
        |> Enum.reduce(0, fn chunk, done ->
          Repo.all(from f in AudioFile, where: f.id in ^chunk)
          |> Task.async_stream(&{&1, read_details(root, &1)},
            max_concurrency: 4,
            ordered: false,
            timeout: :infinity
          )
          |> Enum.each(fn {:ok, {file, {changes, capture}}} ->
            {:ok, _file} = FileHistory.record_read(file, changes, capture)
          end)

          done = done + length(chunk)
          on_progress.(done, total)
          done
        end)

        SongOrbit.Catalogue.start_cataloguing(root)
    end
  end

  defp read_details(root, file) do
    path = Path.join(root.path, file.relative_path)
    probe = FFprobe.probe(path)
    tags = Mutagen.read(path)
    snapshot = TagSnapshots.capture(path, file.format)

    errors =
      for {:error, message} <- [probe, tags] do
        message
      end

    technical =
      case probe do
        {:ok, info} -> info
        {:error, _} -> %{}
      end

    tag_values =
      case tags do
        {:ok, result} -> result
        {:error, _} -> %{tag_format: nil, tags: %{}, pictures: []}
      end

    {hashes, capture} =
      case snapshot do
        {:ok, capture} ->
          {%{file_hash: capture.file_hash, audio_hash: capture.audio_hash, snapshot_error: nil},
           capture}

        {:error, message} ->
          {%{file_hash: nil, audio_hash: nil, snapshot_error: message}, nil}
      end

    changes =
      technical
      |> Map.merge(tag_values)
      |> Map.merge(hashes)
      |> Map.merge(%{
        catalogued_at: nil,
        inspected_at: DateTime.utc_now(:second),
        inspection_error: if(errors == [], do: nil, else: Enum.join(errors, "; "))
      })

    {changes, capture}
  end

  ## Audio Files

  def get_audio_file(%Scope{} = scope, id) do
    with :ok <- Authorization.authorize(scope, :view_library),
         {:ok, id} <- Ecto.UUID.cast(id),
         %AudioFile{} = file <- Repo.get(AudioFile, id) do
      {:ok, Repo.preload(file, :storage_root)}
    else
      {:error, :unauthorized} = error -> error
      _ -> {:error, :not_found}
    end
  end

  @doc "The Audio File's Versions, newest first."
  def list_versions(%Scope{} = scope, %AudioFile{} = file) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok, FileHistory.list_versions(file)}
    end
  end

  @doc "Accepts the audio change a rescan found, clearing the review flag."
  def accept_audio_change(%Scope{} = scope, %AudioFile{} = file) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.transact(fn ->
        file = file |> Ecto.Changeset.change(audio_changed_at: nil) |> Repo.update!()
        FileHistory.add_version!(file, :audio_reviewed, details: %{"by" => scope.user.username})
        {:ok, file}
      end)
    end
  end

  @doc """
  A page of Audio Files across all Storage Roots, by root then path.

  `filter: :missing` keeps only missing Audio Files; `filter: :unreadable`
  only those whose details couldn't be read; `filter: :no_snapshot` only
  those without a Tag Snapshot; `filter: :audio_changed` only those whose
  audio changed and haven't been reviewed.
  """
  def list_audio_files(%Scope{} = scope, opts \\ []) do
    per_page = Keyword.get(opts, :per_page, 50)
    query = filter_audio_files(Keyword.get(opts, :filter))

    with :ok <- Authorization.authorize(scope, :view_library) do
      total = Repo.aggregate(query, :count)
      total_pages = max(div(total + per_page - 1, per_page), 1)
      page = opts |> Keyword.get(:page, 1) |> max(1) |> min(total_pages)

      entries =
        Repo.all(
          from f in query,
            join: r in assoc(f, :storage_root),
            order_by: [r.name, f.relative_path],
            offset: ^((page - 1) * per_page),
            limit: ^per_page,
            preload: [storage_root: r]
        )

      {:ok, %{entries: entries, page: page, total_pages: total_pages, total: total}}
    end
  end

  @attention_filters [:missing, :unreadable, :audio_changed, :no_snapshot]

  defp filter_audio_files(nil), do: AudioFile
  defp filter_audio_files(:missing), do: where(AudioFile, [f], not is_nil(f.missing_since))

  defp filter_audio_files(:unreadable) do
    where(AudioFile, [f], is_nil(f.missing_since) and not is_nil(f.inspection_error))
  end

  defp filter_audio_files(:audio_changed) do
    where(AudioFile, [f], is_nil(f.missing_since) and not is_nil(f.audio_changed_at))
  end

  defp filter_audio_files(:no_snapshot) do
    where(AudioFile, [f], is_nil(f.missing_since) and not is_nil(f.snapshot_error))
  end

  @doc """
  What the library holds, for the Overview. Totals count only Audio Files
  that are present; missing ones are counted separately. `examples` holds
  up to three Audio Files for each kind of problem, so the Overview can
  link straight to them.
  """
  def overview(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      present = from f in AudioFile, where: is_nil(f.missing_since)

      totals =
        Repo.one(
          from f in present,
            select: %{
              audio_files: count(f.id),
              duration_ms: type(coalesce(sum(f.duration_ms), 0), :integer),
              size: type(coalesce(sum(f.size), 0), :integer),
              unreadable: filter(count(f.id), not is_nil(f.inspection_error)),
              no_snapshot: filter(count(f.id), not is_nil(f.snapshot_error)),
              audio_changed: filter(count(f.id), not is_nil(f.audio_changed_at)),
              with_artwork: filter(count(f.id), fragment("cardinality(?) > 0", f.pictures))
            }
        )

      formats =
        Repo.all(
          from f in present,
            group_by: f.format,
            order_by: [desc: count(f.id), asc: f.format],
            select: {f.format, count(f.id)}
        )

      {:ok,
       Map.merge(totals, %{
         missing: Repo.aggregate(filter_audio_files(:missing), :count),
         storage_roots: Repo.aggregate(StorageRoot, :count),
         formats: formats,
         examples: Map.new(@attention_filters, &{&1, examples(&1)})
       })}
    end
  end

  defp examples(filter) do
    Repo.all(
      from f in filter_audio_files(filter),
        join: r in assoc(f, :storage_root),
        order_by: [r.name, f.relative_path],
        limit: 3,
        preload: [storage_root: r]
    )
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

    cond do
      clash ->
        Ecto.Changeset.add_error(changeset, :path, "overlaps the Storage Root \"#{clash.name}\"")

      nested?(path, data_dir()) or nested?(data_dir(), path) ->
        Ecto.Changeset.add_error(changeset, :path, "overlaps SongOrbit's own data folder")

      true ->
        changeset
    end
  end

  defp data_dir, do: Path.expand(Application.fetch_env!(:song_orbit, :data_dir))

  defp nested?(path, dir), do: path == dir or String.starts_with?(path, dir <> "/")
end
