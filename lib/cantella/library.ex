defmodule Cantella.Library do
  @moduledoc """
  The managed music library: Storage Roots and the Audio Files in them.
  """

  import Ecto.Query
  require Logger

  alias Cantella.{Activity, Authorization, Repo, TagSnapshots}
  alias Cantella.Accounts.Scope

  alias Cantella.Library.{
    AudioFile,
    FileHistory,
    InspectWorker,
    Scan,
    Scanner,
    ScanProblem,
    ScanWorker
  }

  alias Cantella.Media.{FFprobe, Mutagen}
  alias Cantella.Library.{StorageCheck, StorageRoot}

  @pubsub Cantella.PubSub
  @scans_topic "scans"
  @storage_roots_topic "storage_roots"

  ## Storage Roots

  @doc "Storage Roots Cantella manages, by name. Removed ones are left out."
  def list_storage_roots(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok, Repo.all(from r in attached_roots(), order_by: r.name)}
    end
  end

  @doc "Removed Storage Roots, with how many Audio Files each still has history for."
  def list_removed_storage_roots(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      {:ok,
       Repo.all(
         from r in StorageRoot,
           as: :root,
           where: not is_nil(r.detached_at),
           order_by: [desc: r.detached_at],
           select: %{
             root: r,
             files:
               subquery(
                 from f in AudioFile,
                   where: f.storage_root_id == parent_as(:root).id,
                   select: count()
               )
           }
       )}
    end
  end

  @doc "Subscribes the caller to `:storage_roots_changed`, sent whenever any Storage Root changes."
  def subscribe_storage_roots, do: Phoenix.PubSub.subscribe(@pubsub, @storage_roots_topic)

  defp broadcast_storage_roots({:ok, _} = result) do
    Phoenix.PubSub.broadcast(@pubsub, @storage_roots_topic, :storage_roots_changed)
    result
  end

  defp broadcast_storage_roots(result), do: result

  defp attached_roots, do: from(r in StorageRoot, where: is_nil(r.detached_at))

  def get_storage_root!(id), do: Repo.get!(StorageRoot, id)
  def get_storage_root(id), do: Repo.get(StorageRoot, id)

  def change_storage_root(root \\ %StorageRoot{}, attrs \\ %{}),
    do: StorageRoot.create_changeset(root, attrs)

  @doc """
  Adds a Storage Root. The directory must be readable; a read-only one is
  allowed (see `check_storage_root/1`). Roots may not overlap, or files would
  be managed twice. Adding the folder of a removed root re-attaches it, with
  its files' history; the next Scan finds them again.
  """
  def create_storage_root(%Scope{} = scope, attrs) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      changeset =
        %StorageRoot{}
        |> StorageRoot.create_changeset(attrs)
        |> validate_readable()
        |> validate_no_overlap()

      path = Ecto.Changeset.get_field(changeset, :path)
      removed = changeset.valid? && Repo.get_by(StorageRoot, path: path)

      case removed do
        %StorageRoot{detached_at: %DateTime{}} ->
          removed
          |> StorageRoot.rename_changeset(%{name: Ecto.Changeset.get_field(changeset, :name)})
          |> Ecto.Changeset.change(detached_at: nil)
          |> Repo.update()

        _ ->
          Repo.insert(changeset)
      end
      |> broadcast_storage_roots()
    end
  end

  def rename_storage_root(%Scope{} = scope, %StorageRoot{} = root, attrs) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      root |> StorageRoot.rename_changeset(attrs) |> Repo.update() |> broadcast_storage_roots()
    end
  end

  @doc """
  Stops managing a Storage Root without losing anything: it's detached.
  Scanning stops; its Audio Files are marked missing and leave the
  catalogue, keeping their history, Tag Snapshots and Recordings. Adding the
  folder again re-attaches it, and the library under a new path is matched
  back by Audio Payload. Never touches files on disk. Removing a root that's
  already removed, or gone, does nothing.
  """
  def remove_storage_root(%Scope{} = scope, %StorageRoot{id: id} = root) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      result =
        Repo.transact(fn ->
          case Repo.one(from r in attached_roots(), where: r.id == ^id, lock: "FOR UPDATE") do
            nil -> {:ok, root}
            root -> {:ok, detach!(root)}
          end
        end)

      with {:ok, _} <- result do
        Cantella.Catalogue.remove_orphans!()
        broadcast_storage_roots(result)
      end
    end
  end

  defp detach!(root) do
    now = DateTime.utc_now(:second)

    {_, gone} =
      Repo.update_all(
        from(f in AudioFile,
          where: f.storage_root_id == ^root.id and is_nil(f.missing_since),
          select: {f.id, f.relative_path}
        ),
        set: [missing_since: now, updated_at: now]
      )

    FileHistory.add_versions(:missing, gone, %{"reason" => "storage_root_removed"})
    gone |> Enum.map(&elem(&1, 0)) |> join_moves()

    # Out of the catalogue until they're found again; the Recording stays as
    # the file's identity there.
    Repo.update_all(from(f in AudioFile, where: f.storage_root_id == ^root.id),
      set: [track_id: nil, catalogued_at: nil]
    )

    root |> Ecto.Changeset.change(detached_at: now) |> Repo.update!()
  end

  @doc """
  Permanently deletes a removed Storage Root's Audio Files, their history,
  and any Tag Snapshot data nothing else uses. `typed_name` must match the
  root's name. Only for a removed root; forgetting one that's gone does
  nothing.
  """
  def forget_storage_root(%Scope{} = scope, %StorageRoot{id: id} = root, typed_name) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      case Repo.get(StorageRoot, id) do
        nil ->
          {:ok, root}

        %StorageRoot{detached_at: nil} ->
          {:error, :not_removed}

        %StorageRoot{name: name} = root ->
          if String.trim(typed_name || "") == name,
            do: forget!(root) |> broadcast_storage_roots(),
            else: {:error, :name_mismatch}
      end
    end
  end

  defp forget!(root) do
    skeletons =
      Repo.all(
        from s in TagSnapshots.TagSnapshot,
          join: f in AudioFile,
          on: s.audio_file_id == f.id,
          where: f.storage_root_id == ^root.id,
          distinct: true,
          select: s.skeleton_hash
      )

    Repo.delete!(root)
    TagSnapshots.delete_unused_skeletons(skeletons)
    Cantella.Catalogue.remove_orphans!()
    {:ok, root}
  end

  @doc "What Cantella can currently do in this Storage Root. Touches the filesystem."
  def check_storage_root(%StorageRoot{path: path}),
    do: Application.get_env(:cantella, :storage_check, StorageCheck).check(path)

  @doc """
  Logs a warning for each Storage Root the app can't read or write, naming
  the user it runs as. Run at startup, so a wrong PUID/PGID or share permission
  shows up in the container log straight away.
  """
  def report_storage_access do
    user = running_as()

    Repo.all(from r in attached_roots(), order_by: r.name)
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

    roots = Repo.all(from r in attached_roots(), where: not is_nil(r.rescan_interval))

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
            # Removing the root mid-walk must not bring its files back.
            if Repo.exists?(from r in attached_roots(), where: r.id == ^scan.storage_root_id) do
              changes = record(scan, result, started_at, on_progress)
              update_scan(scan, [status: :completed] ++ changes)
              start_inspection(scan.storage_root)
            else
              update_scan(scan, status: :failed, error: "The Storage Root was removed")
            end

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
    |> Enum.each(&(&1 |> get_storage_root() |> Cantella.Catalogue.start_cataloguing()))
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
        old.storage_root_id |> get_storage_root() |> Cantella.Catalogue.start_cataloguing()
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
    Phoenix.PubSub.broadcast(@pubsub, @scans_topic, {:scan, scan})
    scan
  end

  ## Reading file details

  @doc "Queues reading technical info and tags for files in the root that need it."
  def start_inspection(%StorageRoot{} = root) do
    {:ok, _job} =
      %{storage_root_id: root.id}
      |> InspectWorker.new(meta: %{label: "Reading file details · #{root.name}"})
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
    case Repo.one(from r in attached_roots(), where: r.id == ^root_id) do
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

        Cantella.Catalogue.start_cataloguing(root)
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
  audio changed and haven't been reviewed; `filter: :possible_moves` only
  those that may be a missing file moved, for a User to decide;
  `filter: :duplicates` only Duplicates, files of a Track held more than
  once as the same file type.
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

  @attention_filters [
    :missing,
    :unreadable,
    :audio_changed,
    :no_snapshot,
    :possible_moves,
    :duplicates,
    :misplaced
  ]

  # Files of removed Storage Roots are left out everywhere: removing a root
  # was deliberate, so its files don't need attention.
  defp filter_audio_files(nil) do
    from f in AudioFile,
      as: :file,
      where: exists(from r in attached_roots(), where: r.id == parent_as(:file).storage_root_id)
  end

  defp filter_audio_files(:missing),
    do: where(filter_audio_files(nil), [f], not is_nil(f.missing_since) and is_nil(f.recycled_at))

  defp filter_audio_files(:unreadable) do
    where(
      filter_audio_files(nil),
      [f],
      is_nil(f.missing_since) and not is_nil(f.inspection_error)
    )
  end

  defp filter_audio_files(:audio_changed) do
    where(
      filter_audio_files(nil),
      [f],
      is_nil(f.missing_since) and not is_nil(f.audio_changed_at)
    )
  end

  # Present files of a Track that has another present file of the same type
  # (FileType): same format and codec, and for lossless files the same
  # resolution. Copies in other formats or qualities don't count.
  defp filter_audio_files(:duplicates) do
    from f in filter_audio_files(nil),
      where:
        is_nil(f.missing_since) and not is_nil(f.track_id) and
          exists(
            from d in AudioFile,
              where:
                d.track_id == parent_as(:file).track_id and d.id != parent_as(:file).id and
                  is_nil(d.missing_since) and d.format == parent_as(:file).format and
                  fragment("? IS NOT DISTINCT FROM ?", d.codec, parent_as(:file).codec) and
                  (fragment("? <> 'flac' AND ? IS DISTINCT FROM 'alac'", d.format, d.codec) or
                     (fragment(
                        "? IS NOT DISTINCT FROM ?",
                        d.bit_depth,
                        parent_as(:file).bit_depth
                      ) and
                        fragment(
                          "? IS NOT DISTINCT FROM ?",
                          d.sample_rate,
                          parent_as(:file).sample_rate
                        )))
          )
  end

  # Present files in a library that doesn't hold their kind (#132):
  # lossy files in a Lossless library, lossless ones in a Lossy one.
  # FLAC, and ALAC in an M4A, are lossless.
  defp filter_audio_files(:misplaced) do
    from f in filter_audio_files(nil),
      join: r in StorageRoot,
      on: r.id == f.storage_root_id,
      where:
        is_nil(f.missing_since) and
          ((r.holds == "lossless" and not (f.format == :flac or f.codec == "alac")) or
             (r.holds == "lossy" and (f.format == :flac or f.codec == "alac")))
  end

  defp filter_audio_files(:possible_moves) do
    from f in filter_audio_files(nil),
      where: f.id in subquery(select(FileHistory.possible_moves(), [m], m.id))
  end

  defp filter_audio_files(:no_snapshot) do
    where(
      filter_audio_files(nil),
      [f],
      is_nil(f.missing_since) and not is_nil(f.snapshot_error)
    )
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
         possible_moves: Repo.aggregate(filter_audio_files(:possible_moves), :count),
         duplicates: Repo.aggregate(filter_audio_files(:duplicates), :count),
         misplaced: Repo.aggregate(filter_audio_files(:misplaced), :count),
         storage_roots: Repo.aggregate(attached_roots(), :count),
         formats: formats,
         families: families(present),
         examples: Map.new(@attention_filters, &{&1, examples(&1)})
       })}
    end
  end

  # How many present files are lossless at CD quality, lossy, or lossless
  # above CD quality (#169), for the Overview's format mix.
  defp families(present) do
    Repo.all(
      from f in present,
        group_by: [f.format, f.codec, f.bit_depth, f.sample_rate],
        select:
          {%{
             format: f.format,
             codec: f.codec,
             bit_depth: f.bit_depth,
             sample_rate: f.sample_rate
           }, count(f.id)}
    )
    |> Enum.reduce(%{lossless: 0, lossy: 0, hires: 0}, fn {file, n}, acc ->
      type = Cantella.Library.FileType.of(file)

      family =
        cond do
          !type.lossless -> :lossy
          Cantella.Library.FileType.cd_quality?(type) -> :lossless
          true -> :hires
        end

      Map.update!(acc, family, &(&1 + n))
    end)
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
        from r in attached_roots(),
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
        Ecto.Changeset.add_error(changeset, :path, "overlaps Cantella's own data folder")

      true ->
        changeset
    end
  end

  defp data_dir, do: Path.expand(Application.fetch_env!(:cantella, :data_dir))

  defp nested?(path, dir), do: path == dir or String.starts_with?(path, dir <> "/")
end
