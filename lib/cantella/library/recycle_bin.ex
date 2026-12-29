defmodule Cantella.Library.RecycleBin do
  @moduledoc """
  The Recycle Bin (#132, #124): one folder, set by an Admin, outside
  every Storage Root so Scans never read it. Files are moved there, never
  deleted, keeping their path in their Storage Root under the root's
  name; Cantella then treats them as gone from the library, not missing.
  A batch can be Restored until it's Emptied. It's never emptied by itself: after `days/0` (30 by default) Needs
  attention lists what's been waiting, to Empty (deleted for good) or
  Dismiss.
  """
  use Ecto.Schema

  import Ecto.Query

  alias Cantella.{Authorization, Repo, Settings}
  alias Cantella.Accounts.Scope
  alias Cantella.Library.{AudioFile, SafeCopy, StorageRoot}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "recycle_batches" do
    field :title, :string
    belongs_to :release, Cantella.Catalogue.Release
    belongs_to :download, Cantella.Acquisition.Download
    field :entries, {:array, :map}, default: []
    field :size, :integer, default: 0
    belongs_to :recycled_by, Cantella.Accounts.User
    field :dismissed_at, :utc_datetime_usec
    field :emptied_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end

  ## Settings

  @doc """
  The Recycle Bin's folder: the one set, else `recycle-bin` inside
  Cantella's own data folder, which is never inside a Storage Root. Made
  when something is first put in it.
  """
  def path, do: Settings.get("recycle_bin_path") || default_path()

  @doc "Whether the Recycle Bin is the default one, because none was set."
  def default?, do: Settings.get("recycle_bin_path") == nil and default_path() != nil

  defp default_path do
    if Application.get_env(:cantella, :recycle_bin_default, true),
      do: Cantella.DataDir.path("recycle-bin")
  end

  @doc "Days before what's in it is listed in Needs attention."
  def days, do: Settings.get("recycle_bin_days", 30)

  @doc """
  Sets the folder: an absolute path Cantella can write to, not inside a
  Storage Root, and with none inside it. Nil unsets it.
  """
  def set_path(%Scope{} = scope, path) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      path = path && String.trim(path)

      cond do
        path in [nil, ""] ->
          Settings.put("recycle_bin_path", nil)

        Path.type(path) != :absolute ->
          {:error, "Give an absolute path, such as /data/recycle-bin."}

        not writable?(path) ->
          {:error, "Cantella can't write to #{path}."}

        root = overlapping_root(path) ->
          {:error, "#{path} overlaps the Storage Root #{root.name}, so Scans would read it."}

        true ->
          Settings.put("recycle_bin_path", Path.expand(path))
      end
    end
  end

  def set_days(%Scope{} = scope, days) when is_integer(days) and days in 1..3650 do
    with :ok <- Authorization.authorize(scope, :manage_settings),
         do: Settings.put("recycle_bin_days", days)
  end

  def set_days(_scope, _days), do: {:error, :invalid}

  defp writable?(path) do
    File.mkdir_p(path) == :ok and
      match?({:ok, %File.Stat{type: :directory, access: :read_write}}, File.stat(path))
  end

  defp overlapping_root(path) do
    path = Path.expand(path)

    Repo.all(from r in StorageRoot, where: is_nil(r.detached_at))
    |> Enum.find(fn root ->
      root_path = Path.expand(root.path)
      within?(path, root_path) or within?(root_path, path)
    end)
  end

  defp within?(path, dir), do: path == dir or String.starts_with?(path, dir <> "/")

  ## Recycling

  @doc """
  Moves Audio Files (with their Storage Root preloaded) to the Recycle
  Bin as one batch: `title`, and optionally the `release_id` and
  `download_id` it's for.
  """
  def recycle(%Scope{} = scope, files, opts) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         bin when is_binary(bin) <-
           path() || {:error, "Set a Recycle Bin in Settings → Storage Roots first."} do
      now = DateTime.utc_now()

      {entries, failed} =
        Enum.reduce_while(files, {[], nil}, fn file, {entries, nil} ->
          from = Path.join(file.storage_root.path, file.relative_path)
          wanted = Path.join([bin, file.storage_root.name, file.relative_path])

          case move_into_bin(from, wanted) do
            {:ok, to} ->
              file
              |> Ecto.Changeset.change(
                recycled_at: now,
                missing_since: DateTime.truncate(now, :second)
              )
              |> Repo.update!()

              entry = %{
                "audio_file_id" => file.id,
                "from" => from,
                "to" => to,
                "size" => file.size
              }

              {:cont, {[entry | entries], nil}}

            {:error, reason} ->
              {:halt, {entries, {from, reason}}}
          end
        end)

      # What did move is listed even when a later file didn't, so it can
      # still be restored.
      batch =
        if entries != [] do
          entries = Enum.reverse(entries)

          Repo.insert!(%__MODULE__{
            title: Keyword.fetch!(opts, :title),
            release_id: opts[:release_id],
            download_id: opts[:download_id],
            entries: entries,
            size: entries |> Enum.map(&(&1["size"] || 0)) |> Enum.sum(),
            recycled_by_id: scope.user.id
          })
        end

      Cantella.Catalogue.resume()

      case failed do
        nil ->
          {:ok, batch}

        {path, reason} ->
          {:error,
           "#{path} couldn't be moved to the Recycle Bin (#{explain(reason)}). " <>
             "#{length(entries)} of #{length(files)} files are in it and can be restored."}
      end
    end
  end

  # A path not taken: "x (2).flac" if "x.flac" is.
  defp free(path, n \\ 1) do
    candidate =
      if n == 1,
        do: path,
        else: Path.rootname(path) <> " (#{n})" <> Path.extname(path)

    if File.exists?(candidate), do: free(path, n + 1), else: candidate
  end

  defp try_move(from, to) do
    with :ok <- File.mkdir_p(Path.dirname(to)) do
      case SafeCopy.rename(from, to) do
        {:error, :exdev} -> SafeCopy.move_across(from, to)
        result -> result
      end
    end
  end

  defp explain(:taken), do: "something else is already there"
  defp explain(reason) when is_binary(reason), do: reason
  defp explain(reason), do: :file.format_error(reason)

  # Into the bin under a name nobody has taken, trying the next if one turns up
  # between choosing it and moving the file.
  defp move_into_bin(from, wanted) do
    to = free(wanted)

    case try_move(from, to) do
      :ok -> {:ok, to}
      {:error, :taken} -> move_into_bin(from, wanted)
      error -> error
    end
  end

  @doc """
  Moves files whose Audio Files live on elsewhere (a Release moved to
  another Storage Root, #132) to the Recycle Bin as one batch. Each of
  `files` is `%{root_name, relative_path, path, size}`: where it is now,
  and where it was in its Storage Root. Returns the files that couldn't be
  moved, with why; they stay where they were.
  """
  def set_aside(%Scope{} = scope, files, opts) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         bin when is_binary(bin) <-
           path() || {:error, "Set a Recycle Bin in Settings → Storage Roots first."} do
      {moved, failed} =
        Enum.reduce(files, {[], []}, fn file, {moved, failed} ->
          wanted = Path.join([bin, file.root_name, file.relative_path])

          case move_into_bin(file.path, wanted) do
            {:ok, to} ->
              {[%{"from" => file.path, "to" => to, "size" => file.size} | moved], failed}

            {:error, reason} ->
              {moved, [{file, reason} | failed]}
          end
        end)

      if moved != [] do
        Repo.insert!(%__MODULE__{
          title: Keyword.fetch!(opts, :title),
          release_id: opts[:release_id],
          entries: moved,
          size: moved |> Enum.map(&(&1["size"] || 0)) |> Enum.sum(),
          recycled_by_id: scope.user.id
        })
      end

      {:ok, Enum.reverse(failed)}
    end
  end

  ## What's in it

  @doc "Batches still in the Recycle Bin, oldest first."
  def batches(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok, Repo.all(from b in __MODULE__, where: is_nil(b.emptied_at), order_by: b.inserted_at)}
    end
  end

  @doc "Its size and when its oldest batch went in."
  def stats do
    Repo.one(
      from b in __MODULE__,
        where: is_nil(b.emptied_at),
        select: %{
          size: type(coalesce(sum(b.size), 0), :integer),
          oldest: min(b.inserted_at),
          count: count(b.id)
        }
    )
  end

  @doc "Batches waiting longer than `days/0`, not dismissed, for Needs attention."
  def waiting do
    since = DateTime.add(DateTime.utc_now(), -days() * 86_400)

    Repo.all(
      from b in __MODULE__,
        where: is_nil(b.emptied_at) and is_nil(b.dismissed_at) and b.inserted_at < ^since,
        order_by: b.inserted_at
    )
  end

  @doc """
  Puts a batch's files back where they were, then scans their Storage
  Roots. Nothing is overwritten: a file whose old place is taken, or that
  is no longer in the bin, stays listed. Returns how many went back and
  why the rest didn't, as `%{restored: n, failed: [{path, why}]}`.
  """
  def restore(%Scope{} = scope, %__MODULE__{emptied_at: nil} = batch) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      roots = Repo.all(from r in StorageRoot, where: is_nil(r.detached_at))

      {restored, failed} =
        Enum.reduce(batch.entries, {[], []}, fn entry, {restored, failed} ->
          root = Enum.find(roots, &within?(entry["from"], Path.expand(&1.path)))

          case put_back(entry, root) do
            :ok ->
              {[{entry, root} | restored], failed}

            {:error, why} ->
              {restored, [{entry, why} | failed]}
          end
        end)

      keep_listed(batch, failed |> Enum.reverse() |> Enum.map(&elem(&1, 0)))

      Cantella.Catalogue.resume()

      for root <- restored |> Enum.map(&elem(&1, 1)) |> Enum.uniq_by(& &1.id),
          do: Cantella.Library.queue_scan(root)

      {:ok,
       %{
         restored: length(restored),
         failed: failed |> Enum.reverse() |> Enum.map(fn {e, why} -> {e["from"], why} end)
       }}
    end
  end

  def restore(%Scope{}, %__MODULE__{}), do: {:error, :already_emptied}

  # A missing root folder is likely an unplugged disk: making it again
  # would put the files somewhere else.
  defp put_back(_entry, nil), do: {:error, "its Storage Root has been removed"}

  defp put_back(%{"from" => from, "to" => to} = entry, root) do
    cond do
      not File.dir?(root.path) -> {:error, "#{root.name} can't be reached"}
      not File.exists?(to) -> {:error, "it's no longer in the Recycle Bin"}
      File.exists?(from) -> {:error, "something else is at its old place"}
      true -> move_back(entry)
    end
  end

  defp move_back(%{"from" => from, "to" => to} = entry) do
    case try_move(to, from) do
      :ok ->
        back_in_library(entry["audio_file_id"], from)

      {:error, reason} ->
        {:error, "it couldn't be moved (#{explain(reason)})"}
    end
  end

  defp back_in_library(nil, _from), do: :ok

  defp back_in_library(id, from) do
    with %AudioFile{} = file <- Repo.get(AudioFile, id) |> Repo.preload(:storage_root),
         ^from <- Path.join(file.storage_root.path, file.relative_path) do
      file
      |> Ecto.Changeset.change(recycled_at: nil, missing_since: nil, catalogued_at: nil)
      |> Repo.update!()

      :ok
    else
      # Catalogued somewhere else since: the scan reads this one as new.
      _ -> :ok
    end
  end

  defp keep_listed(batch, []), do: Repo.delete!(batch)

  defp keep_listed(batch, entries) do
    batch
    |> Ecto.Changeset.change(
      entries: entries,
      size: entries |> Enum.map(&(&1["size"] || 0)) |> Enum.sum()
    )
    |> Repo.update!()
  end

  @doc "Deletes a batch's files for good."
  def empty(%Scope{} = scope, %__MODULE__{emptied_at: nil, id: id}) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      # Read again: the batch on screen may be out of date (a file restored,
      # another recycled to the same place), and what's deleted is for good.
      case Repo.get(__MODULE__, id) do
        %__MODULE__{emptied_at: nil} = batch -> delete_entries(batch)
        _ -> {:error, :already_emptied}
      end
    end
  end

  def empty(%Scope{}, %__MODULE__{}), do: {:error, :already_emptied}

  # Only marked emptied once every file is gone, so a failure is shown and
  # emptying again finishes it.
  defp delete_entries(batch) do
    stuck =
      for entry <- batch.entries,
          result = File.rm(entry["to"]),
          result not in [:ok, {:error, :enoent}],
          do: entry["to"]

    if stuck == [] do
      batch |> Ecto.Changeset.change(emptied_at: DateTime.utc_now()) |> Repo.update()
    else
      {:error, "#{length(stuck)} files couldn't be deleted (is the Recycle Bin read-only?)."}
    end
  end

  @doc "Stops listing a batch in Needs attention; its files stay."
  def dismiss(%Scope{} = scope, %__MODULE__{} = batch) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      batch |> Ecto.Changeset.change(dismissed_at: DateTime.utc_now()) |> Repo.update()
    end
  end

  def get!(id), do: Repo.get!(__MODULE__, id)

  @doc "A batch, or nil when it's gone or `id` isn't one."
  def get(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.get(__MODULE__, id)
      :error -> nil
    end
  end

  @doc false
  def recycled?(%AudioFile{recycled_at: at}), do: at != nil
end
