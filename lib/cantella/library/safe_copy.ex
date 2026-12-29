defmodule Cantella.Library.SafeCopy do
  @moduledoc """
  Puts a file from somewhere untrusted (a download, an upload) into a Storage
  Root without following a symbolic link or overwriting anything (#202).

  It refuses a source that isn't a plain file, a source or destination with a
  link on the way to it, and a path that climbs out of its folder. It writes
  under a hidden name, then takes the final name with a hard link, which fails
  if the name is taken, so two imports can't overwrite each other. Where the
  filesystem has no hard links it checks and renames instead, which leaves a
  race between the two steps.

  One gap is left on purpose: between checking a source and copying it, someone
  with write access to the download folder could swap it for a link. Closing
  that needs an open that refuses links, which Elixir doesn't have.
  """

  @type error :: :not_plain | :taken | :linked_folder | String.t()

  @doc """
  Copies (or, with `move: true`, moves) `source`, a file under the folder
  `base`, to `dest`, a path relative to the Storage Root folder `root`. `tmp`
  is a hidden name for it while it is written.
  """
  @spec place(Path.t(), Path.t(), Path.t(), Path.t(), String.t(), keyword()) ::
          :ok | {:error, error()}
  def place(base, source, root, dest, tmp, opts \\ []) do
    target = Path.join(root, dest)
    partial = Path.join(Path.dirname(target), tmp)

    with :ok <- relative(dest),
         {:ok, source_inside} <- inside(base, source),
         {:ok, dest_inside} <- inside(root, target),
         :ok <- plain_file(source, base, source_inside),
         :ok <- no_link(root, Path.dirname(dest_inside), :linked_folder),
         :ok <- make_folder(Path.dirname(target)),
         :ok <- copy(source, partial),
         :ok <- publish(partial, target) do
      if opts[:move], do: File.rm(source)
      :ok
    end
  end

  @doc """
  Moves the file `from` to `to` on the same disk without replacing anything
  (#252). A plain rename replaces whatever is at `to`; a hard link fails if
  the name is taken, so a file that turns up there between a check and the
  move is never overwritten. Returns `{:error, :taken}` if the name is
  taken, and `{:error, :exdev}` if `to` is on another disk.
  """
  @spec rename(Path.t(), Path.t()) :: :ok | {:error, :taken | :exdev | :file.posix()}
  def rename(from, to) do
    case File.ln(from, to) do
      :ok ->
        case File.rm(from) do
          :ok ->
            :ok

          {:error, reason} ->
            # Leave it where it was, not in two places.
            File.rm(to)
            {:error, reason}
        end

      # On a drive that ignores capitals, "A.flac" is "a.flac": a rename that
      # only changes capitals is the same file, not a clash.
      {:error, :eexist} ->
        if only_capitals_differ?(from, to), do: File.rename(from, to), else: {:error, :taken}

      {:error, :exdev} ->
        {:error, :exdev}

      # No hard links on this filesystem: check, then rename.
      {:error, _} ->
        if match?({:ok, _}, File.lstat(to)), do: {:error, :taken}, else: File.rename(from, to)
    end
  end

  defp only_capitals_differ?(from, to) do
    String.downcase(from) == String.downcase(to) and same_file?(from, to)
  end

  defp same_file?(a, b) do
    with {:ok, %File.Stat{inode: i, major_device: d, minor_device: m}} <- File.stat(a),
         {:ok, %File.Stat{inode: ^i, major_device: ^d, minor_device: ^m}} <- File.stat(b) do
      true
    else
      _ -> false
    end
  end

  @doc """
  Moves the file `from` to `to` on another disk: copies it under a hidden name,
  checks the copy is whole, takes the final name without replacing anything,
  then removes `from`. `{:error, :taken}` if the name is taken.
  """
  @spec move_across(Path.t(), Path.t()) :: :ok | {:error, :taken | String.t()}
  def move_across(from, to) do
    partial = Path.join(Path.dirname(to), ".cantella-#{System.unique_integer([:positive])}.part")

    with :ok <- copy(from, partial),
         :ok <- publish(partial, to) do
      File.rm(from)
      :ok
    end
  end

  @doc """
  Whether a folder on the way to `relative_path` inside the folder `root` is
  a link. The root itself may be one (a mount often is); what's inside it may
  not, because a link there can lead out of the library.
  """
  @spec linked_folder?(Path.t(), Path.t()) :: boolean()
  def linked_folder?(root, relative_path),
    do: no_link(root, Path.dirname(relative_path), :linked_folder) != :ok

  defp relative(dest) do
    if Path.type(dest) == :relative and ".." not in Path.split(dest) and dest != "",
      do: :ok,
      else: {:error, "#{dest} isn't a path inside the library"}
  end

  # The path relative to `folder`, or an error when it isn't inside it.
  defp inside(folder, path) do
    relative = Path.relative_to(path, folder)
    parts = Path.split(relative)

    if Path.type(relative) == :relative and ".." not in parts and relative != ".",
      do: {:ok, relative},
      else: {:error, "#{path} isn't inside #{folder}"}
  end

  defp plain_file(source, base, relative) do
    with :ok <- no_link(base, Path.dirname(relative), :not_plain) do
      case File.lstat(source) do
        {:ok, %File.Stat{type: :regular}} -> :ok
        _ -> {:error, :not_plain}
      end
    end
  end

  # No folder from `folder` down to `relative_dir` may be a link.
  defp no_link(folder, relative_dir, error) do
    linked? =
      relative_dir
      |> Path.split()
      |> Enum.reject(&(&1 == "."))
      |> Enum.scan(folder, &Path.join(&2, &1))
      |> Enum.any?(&match?({:ok, %File.Stat{type: :symlink}}, File.lstat(&1)))

    if linked?, do: {:error, error}, else: :ok
  end

  defp make_folder(folder) do
    case File.mkdir_p(folder) do
      :ok -> :ok
      {:error, reason} -> {:error, "Couldn't make #{folder} (#{reason})"}
    end
  end

  defp copy(source, partial) do
    # Left by an import that was cut off.
    File.rm(partial)

    with :ok <- cp(source, partial),
         :ok <- same_size(source, partial) do
      :ok
    else
      {:error, reason} ->
        File.rm(partial)
        {:error, "Couldn't copy #{Path.basename(source)} (#{reason})"}
    end
  end

  defp cp(source, partial), do: File.cp(source, partial)

  # A copy that came out short (a full disk, a dropped share) is never
  # published, least of all when the source is about to be removed.
  defp same_size(source, partial) do
    with {:ok, %{size: a}} <- File.stat(source),
         {:ok, %{size: b}} <- File.stat(partial) do
      if a == b, do: :ok, else: {:error, "the copy came out #{b} bytes, not #{a}"}
    end
  end

  # A hard link fails if the name is taken, whatever is there, a link included.
  defp publish(partial, target) do
    case File.ln(partial, target) do
      # It is published; a hidden name left behind is only untidy.
      :ok ->
        File.rm(partial)
        :ok

      {:error, :eexist} ->
        File.rm(partial)
        {:error, :taken}

      {:error, _no_hard_links_here} ->
        if File.exists?(target) or match?({:ok, _}, File.lstat(target)) do
          File.rm(partial)
          {:error, :taken}
        else
          File.rename(partial, target)
        end
    end
  end
end
