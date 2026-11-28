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
    FileHistory,
    InspectWorker,
    Roots,
    Scans,
    StorageRoot
  }

  alias Cantella.Media.{FFprobe, Mutagen}

  ## Storage Roots

  defdelegate list_storage_roots(scope), to: Roots
  defdelegate list_removed_storage_roots(scope), to: Roots
  defdelegate subscribe_storage_roots(), to: Roots
  defdelegate get_storage_root!(id), to: Roots
  defdelegate get_storage_root(id), to: Roots
  defdelegate change_storage_root(), to: Roots
  defdelegate change_storage_root(root), to: Roots
  defdelegate change_storage_root(root, attrs), to: Roots
  defdelegate create_storage_root(scope, attrs), to: Roots
  defdelegate rename_storage_root(scope, root, attrs), to: Roots
  defdelegate remove_storage_root(scope, root), to: Roots
  defdelegate forget_storage_root(scope, root, typed_name), to: Roots
  defdelegate check_storage_root(root), to: Roots
  defdelegate report_storage_access(), to: Roots
  defdelegate list_directories(scope, path), to: Roots

  ## Scans

  defdelegate subscribe_scans(), to: Scans
  defdelegate building_phase(), to: Scans
  defdelegate start_scan(scope, root), to: Scans
  defdelegate start_due_scans(), to: Scans
  defdelegate start_due_scans(now), to: Scans
  defdelegate change_rescan_interval(scope, root, attrs), to: Scans
  defdelegate change_holds(scope, root, attrs), to: Scans
  defdelegate queue_scan(root), to: Scans
  defdelegate fail_interrupted_scans(started_before), to: Scans
  defdelegate latest_scans(scope), to: Scans
  defdelegate list_scan_problems(scope, scan), to: Scans
  defdelegate list_scan_problems(scope, scan, limit), to: Scans
  defdelegate perform_scan(scan_id), to: Scans
  defdelegate perform_scan(scan_id, on_progress), to: Scans
  defdelegate moved_from_candidates(file), to: Scans
  defdelegate join_move(scope, file, old), to: Scans

  ## Reading file details

  # Files read between catalogue updates while a long inspection runs.
  @catalogue_every 500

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
    case Repo.one(from r in Roots.attached_roots(), where: r.id == ^root_id) do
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

          # Artists and albums show up as files are read, not only at the end.
          if rem(done, @catalogue_every) < length(chunk) and done < total,
            do: Cantella.Catalogue.start_cataloguing(root)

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

  ## Audio Files and Overview

  defdelegate list_audio_files(scope), to: Attention
  defdelegate list_audio_files(scope, opts), to: Attention
  defdelegate overview(scope), to: Attention
end
