defmodule Cantella.Renaming.Planner do
  @moduledoc false
  # Preview old → new paths for a Release rename.

  import Ecto.Query

  alias Cantella.{Authorization, Library, Naming, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release
  alias Cantella.Library.{AudioFile, SafeCopy, StorageRoot}
  alias Cantella.Naming.Pattern

  # Left behind by Finder and Explorer; a folder holding only these is empty.
  @junk ~w(.DS_Store Thumbs.db desktop.ini)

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
      {:ok, targets} ->
        Enum.count(
          targets,
          &(not is_nil(&1.to) and &1.to != &1.from and &1.file.missing_since == nil)
        )

      {:error, _} ->
        0
    end
  end

  @loses_number "It has no track number in its tags, only in its file name, so renaming it would lose the number. Set the track number first."

  @doc """
  How many of the Release's present files can't be named yet because
  their track number is only in their file name. Doesn't touch the disk.
  """
  def unnameable(%Release{} = release) do
    case targets(release, nil) do
      {:ok, targets} ->
        Enum.count(targets, &(&1.reason == @loses_number and &1.file.missing_since == nil))

      {:error, _} ->
        0
    end
  end

  # Every Audio File of the Release with where its pattern puts it (`to`
  # is nil, with a `reason`, when the pattern gives it no name).
  defp targets(release, one_off) do
    files = for track <- release.tracks, file <- track.audio_files, do: {track, file}
    box = release.box_set_id && Repo.get(Cantella.BoxSets.BoxSet, release.box_set_id)
    release = Naming.prepare(release)
    roots = files |> Enum.map(&elem(&1, 1).storage_root_id) |> Enum.uniq() |> roots()

    with {:ok, patterns} <- patterns(roots, present(one_off) || present(release.naming_pattern)) do
      {:ok,
       Enum.map(files, fn {track, file} ->
         root = roots[file.storage_root_id]
         vars = Naming.variables(release, track, file)

         {to, reason} =
           case Naming.path(patterns[root.id], vars, Path.extname(file.relative_path)) do
             {:ok, to} ->
               # A boxed album stays inside its box's folder.
               to = if box, do: Cantella.BoxSets.within(box, release.title, to), else: to

               if is_nil(track.track_number) and numbered_name?(file),
                 do: {nil, @loses_number},
                 else: {to, nil}

             {:error, message} ->
               {nil, message}
           end

         %{file: file, root: root, from: file.relative_path, to: to, reason: reason}
       end)}
    end
  end

  defp numbered_name?(file),
    do: Path.basename(file.relative_path) =~ ~r/^\d+(\D|$)/

  defp roots(ids),
    do: Repo.all(from r in StorageRoot, where: r.id in ^ids) |> Map.new(&{&1.id, &1})

  defp patterns(roots, override) do
    Enum.reduce_while(roots, {:ok, %{}}, fn {id, root}, {:ok, acc} ->
      case Pattern.parse(override || Naming.pattern_for(root)) do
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
  @doc false
  def taken(root, from_path, to, file_id) do
    to_abs = absolute(root, to)

    cond do
      SafeCopy.linked_folder?(root.path, from_path) or SafeCopy.linked_folder?(root.path, to) ->
        "A folder on its way is a link, so it's left alone"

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
        |> Enum.reject(&(String.starts_with?(&1, ".") or &1 in @junk or AudioFile.format_for(&1)))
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

  @doc false
  def absolute(%StorageRoot{path: root}, "."), do: root
  @doc false
  def absolute(%StorageRoot{path: root}, relative), do: Path.join(root, relative)

  @doc false
  def join(".", name), do: name
  @doc false
  def join(folder, name), do: Path.join(folder, name)

  @doc false
  def display("."), do: "the Storage Root's top folder"
  @doc false
  def display(folder), do: folder <> "/"

  @doc false
  def present(nil), do: nil
  @doc false
  def present(text), do: if(String.trim(text) == "", do: nil, else: text)

  defp escape_like(text), do: String.replace(text, ["\\", "%", "_"], &"\\#{&1}")

  @doc false
  def plural(1, one, _many), do: one
  @doc false
  def plural(_n, _one, many), do: many
end
