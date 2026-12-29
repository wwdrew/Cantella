defmodule Cantella.Library.RootMoves do
  @moduledoc """
  What a Storage Root holds, kept true (#132). A root set to hold lossless
  (or lossy) audio can still end up with the other kind in it: an old
  folder, a download placed before the setting, a Copy. `misplaced/1`
  finds those files, and a Release's can be moved to a root that holds
  its kind.

  A move copies each audio file, checks the copy is identical, then points
  the Audio File at its new place (keeping its history, Tag Snapshots and
  Recording), and puts the original in the Recycle Bin. Nothing is moved
  without an Editor approving the preview first. Only audio files move;
  artwork, rip logs and other files in the folder stay where they are.
  """

  import Ecto.Query

  alias Cantella.{Accounts, Activity, Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Acquisition.Import
  alias Cantella.Catalogue.{Release, Track}
  alias Cantella.Library
  alias Cantella.Library.{AudioFile, FileHistory, RecycleBin, Roots, Scan, StorageRoot}
  alias Cantella.Library.{RootMoveWorker, SafeCopy}

  @doc """
  The Storage Roots holding files of the other kind, `[%{root, wanted,
  files, size, releases, not_in_a_release, destinations}]`. `releases` are
  `%{id, title, artist, files, size}`; `not_in_a_release` the files in no
  Release, `%{id, path, size}`; `destinations` the other roots that hold
  `wanted`'s opposite, which may be none.
  """
  def misplaced(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      roots = Repo.all(from r in Roots.attached_roots(), order_by: r.name)

      found =
        for root <- roots,
            root.holds in ["lossless", "lossy"],
            found = misplaced_in(root, roots),
            found.files > 0,
            do: found

      {:ok, found}
    end
  end

  defp misplaced_in(root, roots) do
    rows =
      Repo.all(
        from f in wrong_files(root),
          left_join: t in Track,
          on: t.id == f.track_id,
          left_join: r in Release,
          on: r.id == t.release_id,
          left_join: a in assoc(r, :artist),
          order_by: f.relative_path,
          select: {r.id, r.title, a.name, f.size, f.id, f.relative_path}
      )

    {catalogued, loose} = Enum.split_with(rows, &elem(&1, 0))
    other = opposite(root.holds)

    %{
      root: root,
      wanted: root.holds,
      files: length(rows),
      size: rows |> Enum.map(&elem(&1, 3)) |> Enum.sum(),
      # Named one by one: nothing else on the page can say which they are.
      not_in_a_release:
        Enum.map(loose, fn {_, _, _, size, id, path} -> %{id: id, path: path, size: size} end),
      releases:
        catalogued
        |> Enum.group_by(fn {id, title, artist, _, _, _} -> {id, title, artist} end)
        |> Enum.map(fn {{id, title, artist}, files} ->
          %{id: id, title: title, artist: artist, files: length(files), size: sum_sizes(files)}
        end)
        |> Enum.sort_by(&{&1.artist || "", &1.title}),
      destinations: Enum.filter(roots, &(&1.id != root.id and Import.holds?(&1, other)))
    }
  end

  defp sum_sizes(files), do: files |> Enum.map(&elem(&1, 3)) |> Enum.sum()

  defp opposite("lossless"), do: "lossy"
  defp opposite("lossy"), do: "lossless"

  # Present files in the root that aren't the kind it holds. The same
  # rule as `FileType.lossless?/2`, as a query.
  defp wrong_files(%StorageRoot{id: id, holds: holds}) do
    lossless =
      dynamic(
        [f],
        f.format in [:flac, :wv] or
          (f.format in [:wav, :aiff] and like(f.codec, "pcm_%")) or
          (f.format == :m4a and f.codec == "alac")
      )

    wrong = if holds == "lossless", do: dynamic(not (^lossless)), else: lossless

    from f in AudioFile,
      where: f.storage_root_id == ^id and is_nil(f.missing_since),
      where: ^wrong
  end

  @doc """
  What moving a Release's wrong files from one root to another would do:
  `{:ok, %{release, from, to, files: [entry], skipped: [entry]}}`, an entry
  being `%{file, from, to, reason}`. Each file keeps its path in the new
  root. `skipped` files stay, with the `reason`.
  """
  def plan(%Scope{} = scope, release_id, %StorageRoot{} = from, %StorageRoot{} = to) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         :ok <- check_roots(from, to),
         %Release{} = release <- Repo.get(Release, release_id) do
      entries =
        Repo.all(
          from f in wrong_files(from),
            join: t in Track,
            on: t.id == f.track_id,
            where: t.release_id == ^release.id,
            order_by: f.relative_path
        )
        |> Enum.map(&entry(&1, from, to))

      {skipped, files} = Enum.split_with(entries, & &1.reason)
      {:ok, %{release: release, from: from, to: to, files: files, skipped: skipped}}
    else
      nil -> {:error, :not_found}
      {:error, _} = error -> error
    end
  end

  defp check_roots(%StorageRoot{id: id}, %StorageRoot{id: id}), do: {:error, :same_root}

  defp check_roots(%StorageRoot{holds: holds}, %StorageRoot{} = to) do
    if holds in ["lossless", "lossy"] and Import.holds?(to, opposite(holds)),
      do: :ok,
      else: {:error, :wrong_root}
  end

  defp entry(file, from, to) do
    source = Path.join(from.path, file.relative_path)
    dest = Path.join(to.path, file.relative_path)

    reason =
      cond do
        Library.check_storage_root(from).status != :ok ->
          "#{from.name} is read-only, so the original can't be moved out of it."

        Library.check_storage_root(to).status != :ok ->
          "Cantella can't write to #{to.name}."

        not match?({:ok, %File.Stat{type: :regular}}, File.lstat(source)) ->
          "The file isn't there, or isn't a plain file any more."

        SafeCopy.linked_folder?(from.path, file.relative_path) or
            SafeCopy.linked_folder?(to.path, file.relative_path) ->
          "A folder on its way is a link, so it's left alone."

        File.exists?(dest) ->
          "A file is already at that place in #{to.name}."

        Repo.exists?(
          from f in AudioFile,
            where: f.storage_root_id == ^to.id and f.relative_path == ^file.relative_path
        ) ->
          "Cantella remembers another file at that place in #{to.name}."

        true ->
          nil
      end

    %{file: file, from: source, to: dest, reason: reason}
  end

  @doc "Queues moving what `plan/4` approved. Nothing happens until the job runs."
  def queue(%Scope{} = scope, release_id, %StorageRoot{} = from, %StorageRoot{} = to) do
    with {:ok, %{files: [_ | _] = files, release: release}} <- plan(scope, release_id, from, to) do
      %{
        "release_id" => release.id,
        "from" => from.id,
        "to" => to.id,
        "user_id" => scope.user.id
      }
      |> RootMoveWorker.new(
        meta: %{
          label: "Moving #{release.title} · #{from.name} → #{to.name}",
          files: length(files)
        }
      )
      |> Oban.insert()
      |> tap(fn _ -> Activity.broadcast_change() end)
    else
      {:ok, %{files: []}} -> {:error, :nothing_to_move}
      error -> error
    end
  end

  @doc false
  # The job. Waits while either root is being scanned, so a Scan never
  # sees a half-finished move.
  def perform(%{
        "release_id" => release_id,
        "from" => from_id,
        "to" => to_id,
        "user_id" => user_id
      }) do
    scope = user_id |> Accounts.get_user!() |> Scope.for_user()
    from = Roots.get_storage_root!(from_id)
    to = Roots.get_storage_root!(to_id)

    if scanning?([from.id, to.id]) do
      {:snooze, 30}
    else
      with {:ok, plan} <- plan(scope, release_id, from, to) do
        move(scope, plan)
      end
    end
  end

  defp scanning?(root_ids),
    do:
      Repo.exists?(from s in Scan, where: s.status == :running and s.storage_root_id in ^root_ids)

  defp move(scope, %{files: files} = plan) do
    # Before anything is copied: the originals have to be set aside after.
    if RecycleBin.path() == nil,
      do: {:error, "Set a Recycle Bin in Settings → Storage Roots first."},
      else: move_files(scope, files, plan)
  end

  defp move_files(scope, files, plan) do
    results = Enum.map(files, &{&1, move_file(&1, plan)})
    moved = for {entry, :ok} <- results, do: entry

    # Not matched on `{:ok, _}`: this runs after the copies, so a refusal has
    # to be reported, not crash the job with the files already moved.
    left =
      case RecycleBin.set_aside(
             scope,
             Enum.map(moved, fn entry ->
               %{
                 root_name: plan.from.name,
                 relative_path: entry.file.relative_path,
                 path: entry.from,
                 size: entry.file.size
               }
             end),
             title: "#{plan.release.title}: moved to #{plan.to.name}",
             release_id: plan.release.id
           ) do
        {:ok, left} -> left
        {:error, why} -> [{nil, "the originals weren't set aside (#{inspect(why)})"}]
      end

    Cantella.Events.broadcast("storage_roots", :storage_roots_changed)
    Activity.broadcast_change()

    failed = for {_entry, {:error, reason}} <- results, do: reason
    problems = failed ++ Enum.map(left, fn {_file, reason} -> reason end)

    if problems == [],
      do: :ok,
      else: {:error, "Some files didn't move: #{Enum.map_join(problems, "; ", &inspect/1)}"}
  end

  # Copied beside its place under a name Scans ignore, checked, and only
  # then put into place and recorded.
  defp move_file(%{file: file, from: source, to: dest}, plan) do
    part = "#{dest}.#{System.unique_integer([:positive])}.part"

    with :ok <- File.mkdir_p(Path.dirname(dest)),
         :ok <- File.cp(source, part),
         :ok <- verify(source, part),
         :ok <- put_in_place(part, dest) do
      record(file, plan)
    else
      {:error, reason} ->
        File.rm(part)
        {:error, reason}
    end
  end

  @doc false
  # Never over a file already there, one that appeared since the plan
  # included: a hard link fails where a rename would replace.
  def put_in_place(part, dest) do
    case File.ln(part, dest) do
      :ok ->
        File.rm(part)

      {:error, :eexist} = taken ->
        taken

      # A disk with no hard links.
      {:error, _} ->
        if File.exists?(dest), do: {:error, :eexist}, else: File.rename(part, dest)
    end
  end

  defp verify(source, copy) do
    if hash(source) == hash(copy), do: :ok, else: {:error, :copy_differs}
  end

  defp hash(path) do
    path
    |> File.stream!(1_048_576)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
  end

  defp record(file, plan) do
    {:ok, _} =
      Repo.transact(fn ->
        file
        |> Ecto.Changeset.change(storage_root_id: plan.to.id)
        |> Repo.update!()

        FileHistory.add_version!(%{file | storage_root_id: plan.to.id}, :moved,
          details: %{"from" => file.relative_path, "from_storage_root_id" => plan.from.id}
        )

        {:ok, file}
      end)

    :ok
  end
end
