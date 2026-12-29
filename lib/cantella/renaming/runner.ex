defmodule Cantella.Renaming.Runner do
  @moduledoc false
  # Create, perform, undo, and recover Renames.

  import Ecto.Query

  alias Cantella.{Activity, Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release
  alias Cantella.Library.{AudioFile, FileHistory, SafeCopy, Scan, StorageRoot}
  alias Cantella.Renaming.{History, Planner, Rename, RenameFile, RenameWorker}

  # Left behind by Finder and Explorer; a folder holding only these is empty.
  @junk ~w(.DS_Store Thumbs.db desktop.ini)

  @doc "Records an approved plan as a Rename and queues carrying it out."
  def create(%Scope{} = scope, %Release{} = release, %{files: [_ | _]} = plan) do
    record(scope, plan,
      kind: :rename,
      release_id: release.id,
      summary:
        "#{release.title}: #{Planner.plural(length(plan.files), "1 file", "#{length(plan.files)} files")}",
      label: release.title
    )
  end

  defp record(scope, plan, opts) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok, rename} =
        Repo.transact(fn ->
          rename =
            Repo.insert!(%Rename{
              kind: Keyword.fetch!(opts, :kind),
              summary: Keyword.fetch!(opts, :summary),
              release_id: opts[:release_id],
              undo_of_id: opts[:undo_of_id],
              user_id: scope.user.id
            })

          # Audio first, so the folders the others follow into exist.
          for entry <- plan.files ++ plan.others, do: insert_file!(rename, entry, :pending)
          for entry <- plan.skipped, do: insert_file!(rename, entry, :skipped)

          {:ok, _job} = enqueue(rename, Keyword.fetch!(opts, :label))
          {:ok, rename}
        end)

      Activity.broadcast_change()
      History.broadcast(rename)
      {:ok, rename}
    end
  end

  defp insert_file!(rename, entry, status) do
    Repo.insert!(%RenameFile{
      rename_id: rename.id,
      storage_root_id: entry.root.id,
      audio_file_id: entry.file && entry.file.id,
      from_path: entry.from,
      to_path: entry.to,
      status: status,
      reason: entry[:reason]
    })
  end

  defp enqueue(rename, label) do
    %{rename_id: rename.id}
    |> RenameWorker.new(meta: %{label: "Rename files · #{label}"})
    |> Oban.insert()
  end

  @doc """
  Carries out a Rename's pending files, then removes folders left empty.
  Waits while a Scan of one of its Storage Roots is running, so the Scan
  doesn't see files half moved.
  """
  def perform(id) do
    case Repo.get(Rename, id) do
      nil ->
        :ok

      rename ->
        if scanning?(rename) do
          {:snooze, 5}
        else
          run(rename)
        end
    end
  end

  defp run(rename) do
    rename = History.update!(rename, status: :running)

    try do
      files = pending_files(rename.id)

      Enum.each(files, fn rename_file ->
        rename_file |> rename_one() |> then(&History.update!(rename_file, &1))
        History.broadcast(rename)
      end)

      removed = remove_empty_folders(files)
      folders = Map.get(rename.details, "removed_folders", []) ++ removed

      History.update!(rename,
        status: :completed,
        details: Map.put(rename.details, "removed_folders", folders)
      )

      Activity.broadcast_change()
      :ok
    rescue
      exception ->
        interrupt!(Repo.reload!(rename))
        reraise exception, __STACKTRACE__
    end
  end

  defp pending_files(rename_id) do
    Repo.all(
      from f in RenameFile,
        where: f.rename_id == ^rename_id and f.status == :pending,
        order_by: [asc: fragment("? IS NULL", f.audio_file_id), asc: f.inserted_at]
    )
  end

  # Moves one file, or says why not: the changes for its RenameFile.
  defp rename_one(%RenameFile{} = rename_file) do
    root = Repo.get!(StorageRoot, rename_file.storage_root_id)
    from = Planner.absolute(root, rename_file.from_path)
    to = Planner.absolute(root, rename_file.to_path)

    with :ok <- still_there(rename_file),
         :ok <- if(File.exists?(from), do: :ok, else: {:failed, "Not found at its path"}),
         :ok <- free(root, rename_file),
         :ok <- mkdir(Path.dirname(to)),
         :ok <- move(from, to) do
      record_renamed!(rename_file)
      [status: :renamed, reason: nil]
    else
      {:skipped, reason} -> [status: :skipped, reason: reason]
      {:failed, reason} -> [status: :failed, reason: reason]
    end
  end

  defp still_there(%RenameFile{audio_file_id: nil}), do: :ok

  defp still_there(%RenameFile{audio_file_id: id, from_path: from}) do
    case Repo.get(AudioFile, id) do
      nil -> {:skipped, "No longer in the library"}
      %AudioFile{missing_since: %DateTime{}} -> {:skipped, "Missing"}
      %AudioFile{relative_path: ^from} -> :ok
      %AudioFile{} -> {:skipped, "Moved since"}
    end
  end

  defp free(root, rename_file) do
    case Planner.taken(
           root,
           rename_file.from_path,
           rename_file.to_path,
           rename_file.audio_file_id
         ) do
      nil -> :ok
      reason -> {:skipped, reason}
    end
  end

  defp mkdir(dir) do
    case File.mkdir_p(dir) do
      :ok -> :ok
      {:error, reason} -> {:failed, "Couldn't make its folder (#{reason})"}
    end
  end

  # Only ever a rename: never a copy and delete.
  defp move(from, to) do
    case SafeCopy.rename(from, to) do
      :ok -> :ok
      {:error, :taken} -> {:skipped, "Something else appeared in its place"}
      {:error, :exdev} -> {:failed, "It would have to be copied to another disk"}
      {:error, reason} -> {:failed, "Couldn't rename it (#{reason})"}
    end
  end

  defp record_renamed!(%RenameFile{audio_file_id: nil}), do: :ok

  defp record_renamed!(%RenameFile{} = rename_file) do
    {:ok, _} =
      Repo.transact(fn ->
        file =
          AudioFile
          |> Repo.get!(rename_file.audio_file_id)
          |> Ecto.Changeset.change(relative_path: rename_file.to_path)
          |> Repo.update!()

        FileHistory.add_version!(file, :renamed,
          details: %{"from" => rename_file.from_path, "rename_id" => rename_file.rename_id}
        )

        {:ok, file}
      end)

    :ok
  end

  # The folders the renamed files left, removed (with their parents) when
  # nothing's left in them; relative to their Storage Root.
  defp remove_empty_folders(files) do
    files
    |> Enum.map(&Repo.reload!/1)
    |> Repo.preload(:storage_root)
    |> Enum.filter(&(&1.status == :renamed))
    |> Enum.map(&{&1.storage_root, Path.dirname(&1.from_path)})
    |> Enum.uniq()
    |> Enum.flat_map(fn {root, folder} -> remove_empty(root, folder) end)
    |> Enum.uniq()
  end

  defp remove_empty(_root, "."), do: []

  defp remove_empty(root, folder) do
    path = Planner.absolute(root, folder)

    with {:ok, names} <- File.ls(path),
         true <- Enum.all?(names, &(&1 in @junk)),
         :ok <- Enum.each(names, &File.rm(Path.join(path, &1))),
         :ok <- File.rmdir(path) do
      [folder | remove_empty(root, Path.dirname(folder))]
    else
      _ -> []
    end
  end

  ## Undo, and finishing an interrupted Rename

  @doc """
  What undoing a Rename would do: each file it renamed goes back, unless
  it has moved or been renamed since, or its old name has been taken.
  Folders it removed come back as files return to them.
  """
  def undo_plan(%Scope{} = scope, %Rename{} = rename) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      rename = Repo.preload(rename, [files: [:audio_file, :storage_root]], force: true)

      entries =
        for f <- rename.files, f.status == :renamed do
          entry = %{
            file: f.audio_file,
            root: f.storage_root,
            from: f.to_path,
            to: f.from_path,
            reason: nil
          }

          %{entry | reason: undo_reason(f, entry)}
        end

      {skipped, entries} = Enum.split_with(entries, & &1.reason)
      {files, others} = Enum.split_with(entries, & &1.file)

      {:ok, %{files: files, others: others, skipped: skipped, unchanged: 0, notices: []}}
    end
  end

  defp undo_reason(rename_file, entry) do
    cond do
      rename_file.audio_file_id && is_nil(entry.file) ->
        "No longer in the library"

      entry.file && entry.file.missing_since ->
        "Missing"

      entry.file && entry.file.relative_path != entry.from ->
        "Moved or renamed since"

      is_nil(entry.file) and not File.exists?(Planner.absolute(entry.root, entry.from)) ->
        "Not found at #{entry.from}"

      true ->
        Planner.taken(entry.root, entry.from, entry.to, entry.file && entry.file.id)
    end
  end

  @doc "Undoes a Rename with its `undo_plan/2`, as a Rename of its own."
  def undo(%Scope{} = scope, %Rename{} = rename, plan) do
    rename = Repo.preload(rename, :release)
    title = (rename.release && rename.release.title) || rename.summary

    if plan.files ++ plan.others == [] do
      {:error, "Nothing can be put back"}
    else
      record(scope, plan,
        kind: :undo,
        release_id: rename.release_id,
        undo_of_id: rename.id,
        summary:
          "Undid renaming #{title}: #{Planner.plural(length(plan.files), "1 file", "#{length(plan.files)} files")}",
        label: title
      )
    end
  end

  @doc "Carries on with an interrupted Rename's files that weren't renamed."
  def finish(%Scope{} = scope, %Rename{status: :interrupted} = rename) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      rename = rename |> Repo.preload(:release) |> History.update!(status: :pending)
      {:ok, _job} = enqueue(rename, (rename.release && rename.release.title) || rename.summary)
      Activity.broadcast_change()
      {:ok, rename}
    end
  end

  @doc """
  Marks Renames left running by a previous run of the app as interrupted,
  first recording any file that did reach its new name.
  """
  def recover_interrupted(started_before) do
    Repo.all(from r in Rename, where: r.status == :running and r.updated_at < ^started_before)
    |> Enum.each(&interrupt!/1)
  end

  defp interrupt!(rename) do
    for rename_file <- Repo.all(pending_query(rename.id)) |> Repo.preload(:storage_root) do
      from = Planner.absolute(rename_file.storage_root, rename_file.from_path)
      to = Planner.absolute(rename_file.storage_root, rename_file.to_path)

      if File.exists?(to) and not File.exists?(from) and still_there(rename_file) == :ok do
        record_renamed!(rename_file)
        History.update!(rename_file, status: :renamed)
      end
    end

    rename = History.update!(rename, status: :interrupted)
    Activity.broadcast_change()
    rename
  end

  defp pending_query(rename_id),
    do: from(f in RenameFile, where: f.rename_id == ^rename_id and f.status == :pending)

  defp scanning?(rename) do
    roots = from f in RenameFile, where: f.rename_id == ^rename.id, select: f.storage_root_id

    Repo.exists?(
      from s in Scan, where: s.status == :running and s.storage_root_id in subquery(roots)
    )
  end

  @doc "Whether a Rename in one of these Storage Roots is under way, so a Scan should wait."
  def renaming?(storage_root_id) do
    Repo.exists?(
      from f in RenameFile,
        join: r in assoc(f, :rename),
        where: f.storage_root_id == ^storage_root_id and r.status == :running
    )
  end
end
