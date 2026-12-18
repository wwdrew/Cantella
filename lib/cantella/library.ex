defmodule Cantella.Library do
  @moduledoc """
  The managed music library: Storage Roots and the Audio Files in them.
  """

  import Ecto.Query

  alias Cantella.{Activity, Authorization, Repo, TagSnapshots}
  alias Cantella.Accounts.Scope

  alias Cantella.Library.{
    Attention,
    AudioFile,
    AudioFileVersion,
    FileHistory,
    InspectWorker,
    RootMoves,
    Roots,
    Scan,
    ScanProblem,
    Scans,
    StorageCheck,
    StorageRoot
  }

  alias Cantella.Media.{FFprobe, Mutagen}

  @typep scope :: Scope.t()
  @typep unauthorized :: {:error, :unauthorized}
  @typep saved(t) :: {:ok, t} | {:error, Ecto.Changeset.t() | :unauthorized}

  ## Storage Roots

  @spec list_storage_roots(scope) :: {:ok, [StorageRoot.t()]} | unauthorized
  defdelegate list_storage_roots(scope), to: Roots

  @spec list_removed_storage_roots(scope) ::
          {:ok, [%{root: StorageRoot.t(), files: non_neg_integer()}]} | unauthorized
  defdelegate list_removed_storage_roots(scope), to: Roots
  @spec subscribe_storage_roots() :: :ok | {:error, term()}
  defdelegate subscribe_storage_roots(), to: Roots
  @spec get_storage_root!(Ecto.UUID.t()) :: StorageRoot.t()
  defdelegate get_storage_root!(id), to: Roots
  @spec get_storage_root(Ecto.UUID.t()) :: StorageRoot.t() | nil
  defdelegate get_storage_root(id), to: Roots
  @spec change_storage_root() :: Ecto.Changeset.t()
  defdelegate change_storage_root(), to: Roots
  @spec change_storage_root(StorageRoot.t()) :: Ecto.Changeset.t()
  defdelegate change_storage_root(root), to: Roots
  @spec change_storage_root(StorageRoot.t(), map()) :: Ecto.Changeset.t()
  defdelegate change_storage_root(root, attrs), to: Roots
  @spec create_storage_root(scope, map()) :: saved(StorageRoot.t())
  defdelegate create_storage_root(scope, attrs), to: Roots
  @spec rename_storage_root(scope, StorageRoot.t(), map()) :: saved(StorageRoot.t())
  defdelegate rename_storage_root(scope, root, attrs), to: Roots
  defdelegate remove_storage_root(scope, root), to: Roots
  defdelegate forget_storage_root(scope, root, typed_name), to: Roots
  @spec check_storage_root(StorageRoot.t()) :: StorageCheck.t()
  defdelegate check_storage_root(root), to: Roots
  defdelegate report_storage_access(), to: Roots
  @spec list_directories(scope, String.t()) :: {:ok, [String.t()]} | {:error, term()}
  defdelegate list_directories(scope, path), to: Roots

  ## Scans

  @spec subscribe_scans() :: :ok | {:error, term()}
  defdelegate subscribe_scans(), to: Scans
  @spec building_phase() :: :scanning | :reading | :cataloguing | nil
  defdelegate building_phase(), to: Scans

  @spec start_scan(scope, StorageRoot.t()) ::
          {:ok, Scan.t()} | {:error, :already_scanning | :removed | :unauthorized | term()}
  defdelegate start_scan(scope, root), to: Scans
  @spec start_due_scans() :: :ok
  defdelegate start_due_scans(), to: Scans
  @spec start_due_scans(DateTime.t()) :: :ok
  defdelegate start_due_scans(now), to: Scans
  @spec change_rescan_interval(scope, StorageRoot.t(), map()) :: saved(StorageRoot.t())
  defdelegate change_rescan_interval(scope, root, attrs), to: Scans
  @spec change_holds(scope, StorageRoot.t(), map()) :: saved(StorageRoot.t())
  defdelegate change_holds(scope, root, attrs), to: Scans
  @spec queue_scan(StorageRoot.t()) :: {:ok, Scan.t()} | {:error, term()}
  defdelegate queue_scan(root), to: Scans
  defdelegate fail_interrupted_scans(started_before), to: Scans
  @spec latest_scans(scope) :: {:ok, %{Ecto.UUID.t() => Scan.t()}} | unauthorized
  defdelegate latest_scans(scope), to: Scans
  @spec list_scan_problems(scope, Scan.t()) :: {:ok, [ScanProblem.t()]} | unauthorized
  defdelegate list_scan_problems(scope, scan), to: Scans

  @spec list_scan_problems(scope, Scan.t(), pos_integer()) ::
          {:ok, [ScanProblem.t()]} | unauthorized
  defdelegate list_scan_problems(scope, scan, limit), to: Scans
  defdelegate perform_scan(scan_id), to: Scans
  defdelegate perform_scan(scan_id, on_progress), to: Scans
  @spec moved_from_candidates(AudioFile.t()) :: [AudioFile.t()]
  defdelegate moved_from_candidates(file), to: Scans

  @spec join_move(scope, AudioFile.t(), AudioFile.t()) ::
          {:ok, AudioFile.t()} | {:error, :not_a_possible_move | :unauthorized}
  defdelegate join_move(scope, file, old), to: Scans

  ## Keeping roots to what they hold

  defdelegate misplaced_files(scope), to: RootMoves, as: :misplaced
  defdelegate plan_root_move(scope, release_id, from, to), to: RootMoves, as: :plan
  defdelegate queue_root_move(scope, release_id, from, to), to: RootMoves, as: :queue

  ## Reading file details

  # Files read between catalogue updates while a long inspection runs.
  @catalogue_every 500
  # Tag reads are small and wait on the network, so many run at once. Hashing
  # reads whole files, so the NAS link is the limit and more wouldn't help.
  @tag_readers 16
  @hash_readers 4

  @doc "Queues reading technical info and tags for files in the root that need it."
  @spec start_inspection(StorageRoot.t()) :: :ok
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
    case Repo.one(from r in Roots.attached_roots(), where: r.id == ^root_id) do
      nil ->
        :ok

      root ->
        # A new file is read in two passes so the catalogue doesn't wait on
        # the slow one: tags and technical info first (a few KB each, so many
        # at once), then the whole-file hashes and Tag Snapshot (bandwidth
        # bound, so fewer). Files already hashed are re-read in one go, since
        # comparing their hashes is how a change is noticed.
        base =
          from f in AudioFile,
            where: f.storage_root_id == ^root_id and is_nil(f.missing_since),
            order_by: f.relative_path,
            select: f.id

        unhashed = from f in base, where: is_nil(f.audio_hash) and is_nil(f.snapshot_error)

        quick = Repo.all(from f in unhashed, where: is_nil(f.inspected_at))

        full =
          Repo.all(
            from f in base,
              where:
                is_nil(f.inspected_at) and
                  (not is_nil(f.audio_hash) or not is_nil(f.snapshot_error))
          )

        hashing = Repo.all(unhashed)

        total = length(quick) + length(full) + length(hashing)
        on_progress.(0, total)

        done =
          read_in_chunks(quick, 0, total, on_progress, root,
            concurrency: @tag_readers,
            read: &read_tags/2,
            catalogue?: true
          )

        done =
          read_in_chunks(full, done, total, on_progress, root,
            concurrency: @hash_readers,
            read: &read_details/2,
            catalogue?: true
          )

        read_in_chunks(hashing, done, total, on_progress, root,
          concurrency: @hash_readers,
          read: &read_hashes/2,
          catalogue?: false
        )

        Cantella.Catalogue.start_cataloguing(root)
    end
  end

  defp read_in_chunks(ids, done, total, on_progress, root, opts) do
    ids
    |> Enum.chunk_every(100)
    |> Enum.reduce(done, fn chunk, done ->
      Repo.all(from f in AudioFile, where: f.id in ^chunk)
      |> Task.async_stream(&{&1, opts[:read].(root, &1)},
        max_concurrency: opts[:concurrency],
        ordered: false,
        timeout: :infinity
      )
      |> Enum.each(fn {:ok, {file, {changes, capture}}} ->
        {:ok, _file} = FileHistory.record_read(file, changes, capture)
      end)

      before = done
      done = done + length(chunk)
      on_progress.(done, total)

      # Artists and albums show up as files are read, not only at the end.
      if opts[:catalogue?] and div(done, @catalogue_every) > div(before, @catalogue_every),
        do: Cantella.Catalogue.start_cataloguing(root)

      done
    end)
  end

  # Pass one: no file contents beyond the tags, so nothing is hashed yet.
  defp read_tags(root, file) do
    path = Path.join(root.path, file.relative_path)
    probe = FFprobe.probe(path)
    tags = Mutagen.read(path)

    errors = for {:error, message} <- [probe, tags], do: message
    technical = with {:ok, info} <- probe, do: info, else: (_ -> %{})

    tag_values =
      case tags do
        {:ok, result} -> result
        {:error, _} -> %{tag_format: nil, tags: %{}, pictures: []}
      end

    changes =
      technical
      |> Map.merge(tag_values)
      |> Map.merge(%{
        integrity_checked_at: nil,
        integrity_problem: nil,
        catalogued_at: nil,
        inspected_at: DateTime.utc_now(:second),
        inspection_error: if(errors == [], do: nil, else: Enum.join(errors, "; "))
      })

    {changes, nil}
  end

  # Pass two: hashes and the baseline Tag Snapshot, leaving the tags alone.
  defp read_hashes(root, file) do
    case TagSnapshots.capture(Path.join(root.path, file.relative_path), file.format) do
      {:ok, capture} ->
        {%{file_hash: capture.file_hash, audio_hash: capture.audio_hash, snapshot_error: nil},
         capture}

      {:error, message} ->
        {%{snapshot_error: message}, nil}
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
        integrity_checked_at: nil,
        integrity_problem: nil,
        catalogued_at: nil,
        inspected_at: DateTime.utc_now(:second),
        inspection_error: if(errors == [], do: nil, else: Enum.join(errors, "; "))
      })

    {changes, capture}
  end

  ## Audio Files

  @spec get_audio_file(scope, term()) ::
          {:ok, AudioFile.t()} | {:error, :not_found | :unauthorized}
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
  @spec list_versions(scope, AudioFile.t()) :: {:ok, [AudioFileVersion.t()]} | unauthorized
  def list_versions(%Scope{} = scope, %AudioFile{} = file) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok, FileHistory.list_versions(file)}
    end
  end

  @doc "Accepts the audio change a rescan found, clearing the review flag."
  @spec accept_audio_change(scope, AudioFile.t()) :: {:ok, AudioFile.t()} | unauthorized
  def accept_audio_change(%Scope{} = scope, %AudioFile{} = file) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.transact(fn ->
        file = file |> Ecto.Changeset.change(audio_changed_at: nil) |> Repo.update!()
        FileHistory.add_version!(file, :audio_reviewed, details: %{"by" => scope.user.username})
        {:ok, file}
      end)
    end
  end

  ## Audio Files and Overview

  defdelegate list_audio_files(scope), to: Attention
  defdelegate list_audio_files(scope, opts), to: Attention
  defdelegate overview(scope), to: Attention
end
