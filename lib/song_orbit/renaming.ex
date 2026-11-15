defmodule SongOrbit.Renaming do
  @moduledoc """
  Renaming a Release's files to where their Naming Pattern puts them
  (ADR-0010), only when an Editor asks. `plan/3` previews old → new paths
  per Copy, each inside its own Storage Root; an approved plan becomes a
  Rename, carried out by `RenameWorker`, and can be undone.

  Nothing is ever overwritten: a name that's taken, by a file on disk or
  by another file in the plan, is skipped. A file is only ever renamed,
  never copied and deleted, so one that would have to cross disks stays
  where it is. The Audio File keeps its identity, history and Tag
  Snapshots; only its path changes.

  Other files in a folder (artwork, cue sheets, a "Scans" folder) follow
  when all of the folder's audio goes to one new folder. Folders left
  empty, or holding only `.DS_Store` or `Thumbs.db`, are removed.
  """

  import Ecto.Query

  alias SongOrbit.{Activity, Authorization, Library, Naming, Repo}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Catalogue.Release
  alias SongOrbit.Library.{AudioFile, FileHistory, Scan, StorageRoot}
  alias SongOrbit.Naming.Pattern
  alias SongOrbit.Renaming.{Rename, RenameFile, RenameWorker}

  @pubsub SongOrbit.PubSub

  # Left behind by Finder and Explorer; a folder holding only these is empty.
  @junk ~w(.DS_Store Thumbs.db desktop.ini)

  ## Planning

  @doc """
  What renaming the Release's files would do. `:pattern` replaces every
  Storage Root's own pattern for this once.

  Returns `%{files: [entry], others: [entry], skipped: [entry], unchanged:
  count, notices: [text]}`, where an entry is `%{file: Audio File or nil,
  root, from, to, reason}`: `files` are the Audio Files to rename,
  `others` the other files and folders that follow them, and `skipped`
  what stays, with the `reason`.
  """
  def plan(%Scope{} = scope, %Release{} = release, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, targets} <- targets(release, opts[:pattern]) do
      roots = targets |> Enum.map(& &1.root) |> Enum.uniq_by(& &1.id)
      writable = for root <- roots, Library.check_storage_root(root).status == :ok, do: root.id

      {unchanged, moving} = Enum.split_with(targets, &(&1.to == &1.from))

      entries =
        moving
        |> Enum.map(&Map.put(&1, :reason, reason(&1, writable)))
        |> clashes()

      {skipped, files} = Enum.split_with(entries, & &1.reason)
      {others, notices} = others(files)
      {skipped_others, others} = Enum.split_with(others, & &1.reason)

      {:ok,
       %{
         files: files,
         others: others,
         skipped: skipped ++ skipped_others,
         unchanged: length(unchanged),
         notices: notices
       }}
    end
  end

  @doc """
  How many of the Release's present files aren't where their Naming
  Pattern puts them. Doesn't touch the disk.
  """
  def mismatched(%Release{} = release) do
    case targets(release, nil) do
      {:ok, targets} -> Enum.count(targets, &(&1.to != &1.from and &1.file.missing_since == nil))
      {:error, _} -> 0
    end
  end

  # Every Audio File of the Release with where its pattern puts it (`to`
  # is nil, with a `reason`, when the pattern gives it no name).
  defp targets(release, one_off) do
    files = for track <- release.tracks, file <- track.audio_files, do: {track, file}
    roots = files |> Enum.map(&elem(&1, 1).storage_root_id) |> Enum.uniq() |> roots()

    with {:ok, patterns} <- patterns(roots, one_off) do
      {:ok,
       Enum.map(files, fn {track, file} ->
         root = roots[file.storage_root_id]
         vars = Naming.variables(release, track, file)

         {to, reason} =
           case Naming.path(patterns[root.id], vars, Path.extname(file.relative_path)) do
             {:ok, to} -> {to, nil}
             {:error, message} -> {nil, message}
           end

         %{file: file, root: root, from: file.relative_path, to: to, reason: reason}
       end)}
    end
  end

  defp roots(ids),
    do: Repo.all(from r in StorageRoot, where: r.id in ^ids) |> Map.new(&{&1.id, &1})

  defp patterns(roots, one_off) do
    Enum.reduce_while(roots, {:ok, %{}}, fn {id, root}, {:ok, acc} ->
      case Pattern.parse(present(one_off) || Naming.pattern_for(root)) do
        {:ok, nodes} -> {:cont, {:ok, Map.put(acc, id, nodes)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp reason(%{reason: reason}, _writable) when is_binary(reason), do: reason
  defp reason(%{file: %{missing_since: %DateTime{}}}, _writable), do: "Missing"

  defp reason(entry, writable) do
    cond do
      entry.root.id not in writable ->
        "Its Storage Root is read-only"

      not File.exists?(absolute(entry.root, entry.from)) ->
        "Not found at its path. Scan it first."

      true ->
        taken(entry.root, entry.from, entry.to, entry.file && entry.file.id)
    end
  end

  # Why `to` can't be used, or nil. A name differing only in case is the
  # same file on some disks, so that's allowed.
  defp taken(root, from_path, to, file_id) do
    to_abs = absolute(root, to)

    cond do
      File.exists?(to_abs) and not same_file?(absolute(root, from_path), to_abs) ->
        "Something's already at #{to}"

      Repo.exists?(another_file_at(root, to, file_id)) ->
        "A missing file was last seen at #{to}"

      true ->
        nil
    end
  end

  defp another_file_at(root, path, nil),
    do: from(f in AudioFile, where: f.storage_root_id == ^root.id and f.relative_path == ^path)

  defp another_file_at(root, path, file_id),
    do: where(another_file_at(root, path, nil), [f], f.id != ^file_id)

  defp same_file?(a, b) do
    with {:ok, %{inode: inode, major_device: dev}} <- File.stat(a),
         {:ok, %{inode: ^inode, major_device: ^dev}} <- File.stat(b),
         do: true,
         else: (_ -> false)
  end

  # Files the plan would give the same name: none of them are renamed.
  defp clashes(entries) do
    counts =
      entries
      |> Enum.reject(& &1.reason)
      |> Enum.frequencies_by(&{&1.root.id, String.downcase(&1.to)})

    Enum.map(entries, fn entry ->
      if is_nil(entry.reason) and counts[{entry.root.id, String.downcase(entry.to)}] > 1,
        do: %{entry | reason: "Another file would also be named #{entry.to}"},
        else: entry
    end)
  end

  # The other files and folders that follow their folder's audio, and
  # notices for the folders whose other files stay.
  defp others(files) do
    files
    |> Enum.group_by(&{&1.root, Path.dirname(&1.from)})
    |> Enum.map(fn {{root, folder}, moving} ->
      rest = folder_contents(root, folder)
      destinations = moving |> Enum.map(&Path.dirname(&1.to)) |> Enum.uniq()
      whole? = all_audio_moving?(root, folder, moving)

      cond do
        rest == [] ->
          {[], []}

        whole? and length(destinations) == 1 and hd(destinations) != folder ->
          [to_folder] = destinations

          {Enum.map(rest, fn name ->
             from = join(folder, name)
             to = join(to_folder, name)
             %{file: nil, root: root, from: from, to: to, reason: taken(root, from, to, nil)}
           end), []}

        true ->
          {[],
           [
             "#{plural(length(rest), "1 other file stays", "#{length(rest)} other files stay")} in #{display(folder)}: its audio isn't all going to one new folder"
           ]}
      end
    end)
    |> Enum.unzip()
    |> then(fn {others, notices} -> {List.flatten(others), List.flatten(notices)} end)
  end

  # Every present Audio File directly in the folder is in the plan.
  defp all_audio_moving?(root, folder, moving) do
    prefix = if folder == ".", do: "", else: folder <> "/"

    in_folder =
      Repo.all(
        from f in AudioFile,
          where:
            f.storage_root_id == ^root.id and is_nil(f.missing_since) and
              like(f.relative_path, ^"#{escape_like(prefix)}%") and
              not like(f.relative_path, ^"#{escape_like(prefix)}%/%"),
          select: f.id
      )

    MapSet.new(in_folder) == MapSet.new(moving, & &1.file.id)
  end

  # What's in a folder besides its audio: files, and folders with no audio
  # in them. Hidden files and Finder/Explorer leftovers aren't counted.
  defp folder_contents(root, folder) do
    path = absolute(root, folder)

    case File.ls(path) do
      {:ok, names} ->
        names
        |> Enum.reject(&(String.starts_with?(&1, ".") or &1 in @junk))
        |> Enum.reject(&AudioFile.format_for/1)
        |> Enum.filter(fn name ->
          full = Path.join(path, name)
          File.regular?(full) or (File.dir?(full) and not has_audio?(full))
        end)
        |> Enum.sort()

      {:error, _} ->
        []
    end
  end

  defp has_audio?(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        Enum.any?(names, fn name ->
          full = Path.join(dir, name)
          AudioFile.format_for(name) != nil or (File.dir?(full) and has_audio?(full))
        end)

      {:error, _} ->
        true
    end
  end

  ## Approving and carrying out

  @doc "Records an approved plan as a Rename and queues carrying it out."
  def create(%Scope{} = scope, %Release{} = release, %{files: [_ | _]} = plan) do
    record(scope, plan,
      kind: :rename,
      release_id: release.id,
      summary:
        "#{release.title}: #{plural(length(plan.files), "1 file", "#{length(plan.files)} files")}",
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
      broadcast(rename)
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
    rename = update!(rename, status: :running)

    try do
      files = pending_files(rename.id)

      Enum.each(files, fn rename_file ->
        rename_file |> rename_one() |> then(&update!(rename_file, &1))
        broadcast(rename)
      end)

      removed = remove_empty_folders(files)
      folders = Map.get(rename.details, "removed_folders", []) ++ removed

      update!(rename,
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
    from = absolute(root, rename_file.from_path)
    to = absolute(root, rename_file.to_path)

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
    case taken(root, rename_file.from_path, rename_file.to_path, rename_file.audio_file_id) do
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
    case File.rename(from, to) do
      :ok -> :ok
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
    path = absolute(root, folder)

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

      is_nil(entry.file) and not File.exists?(absolute(entry.root, entry.from)) ->
        "Not found at #{entry.from}"

      true ->
        taken(entry.root, entry.from, entry.to, entry.file && entry.file.id)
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
          "Undid renaming #{title}: #{plural(length(plan.files), "1 file", "#{length(plan.files)} files")}",
        label: title
      )
    end
  end

  @doc "Carries on with an interrupted Rename's files that weren't renamed."
  def finish(%Scope{} = scope, %Rename{status: :interrupted} = rename) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      rename = rename |> Repo.preload(:release) |> update!(status: :pending)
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
      from = absolute(rename_file.storage_root, rename_file.from_path)
      to = absolute(rename_file.storage_root, rename_file.to_path)

      if File.exists?(to) and not File.exists?(from) and still_there(rename_file) == :ok do
        record_renamed!(rename_file)
        update!(rename_file, status: :renamed)
      end
    end

    rename = update!(rename, status: :interrupted)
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

  ## Reading Renames

  @doc """
  Interrupted Renames not yet undone, for Needs attention. Read in one
  query, so the count always matches the examples.
  """
  def attention do
    interrupted =
      Repo.all(
        from r in Rename,
          as: :rename,
          where: r.status == :interrupted,
          where: not exists(from u in Rename, where: u.undo_of_id == parent_as(:rename).id),
          order_by: [desc: r.inserted_at]
      )

    %{count: length(interrupted), examples: Enum.take(interrupted, 3)}
  end

  @doc "A page of Renames, newest first, with their files."
  def list(%Scope{} = scope, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      per_page = 50
      page = max(Keyword.get(opts, :page, 1), 1)
      total = Repo.aggregate(Rename, :count)

      entries =
        Repo.all(
          from r in Rename,
            order_by: [desc: r.inserted_at],
            offset: ^((page - 1) * per_page),
            limit: ^per_page,
            preload: [:user, :files]
        )

      {:ok,
       %{
         entries: entries,
         page: page,
         total_pages: max(div(total + per_page - 1, per_page), 1),
         total: total
       }}
    end
  end

  @doc "A Rename with its files, user, Release and undos."
  def get!(id) do
    Rename
    |> Repo.get!(id)
    |> Repo.preload([
      :user,
      :release,
      :undo_of,
      :undone_by,
      files: from(f in RenameFile, order_by: [f.from_path])
    ])
    |> Repo.preload(files: :storage_root)
  end

  @doc "The Release's most recent Rename, or nil."
  def latest(release_id) do
    Repo.one(
      from r in Rename,
        where: r.release_id == ^release_id,
        order_by: [desc: r.inserted_at],
        limit: 1,
        preload: [:files]
    )
  end

  @doc "Subscribes to `{:rename, rename}` for a Release's Renames."
  def subscribe(release_id), do: Phoenix.PubSub.subscribe(@pubsub, topic(release_id))

  defp broadcast(%Rename{release_id: nil}), do: :ok

  defp broadcast(%Rename{} = rename),
    do: Phoenix.PubSub.broadcast(@pubsub, topic(rename.release_id), {:rename, rename})

  defp topic(release_id), do: "renames:#{release_id}"

  ## Helpers

  defp update!(%Rename{} = rename, changes) do
    rename = rename |> Ecto.Changeset.change(changes) |> Repo.update!()
    broadcast(rename)
    rename
  end

  defp update!(%RenameFile{} = file, changes),
    do: file |> Ecto.Changeset.change(changes) |> Repo.update!()

  defp absolute(%StorageRoot{path: root}, "."), do: root
  defp absolute(%StorageRoot{path: root}, relative), do: Path.join(root, relative)

  defp join(".", name), do: name
  defp join(folder, name), do: Path.join(folder, name)

  defp display("."), do: "the Storage Root's top folder"
  defp display(folder), do: folder <> "/"

  defp present(nil), do: nil
  defp present(text), do: if(String.trim(text) == "", do: nil, else: text)

  defp escape_like(text), do: String.replace(text, ["\\", "%", "_"], &"\\#{&1}")

  defp plural(1, one, _many), do: one
  defp plural(_n, _one, many), do: many
end
