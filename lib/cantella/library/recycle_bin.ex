defmodule Cantella.Library.RecycleBin do
  @moduledoc """
  The Recycle Bin (#132, #124): one folder, set by an Admin, outside
  every Storage Root so Scans never read it. Files are moved there, never
  deleted, keeping their path in their Storage Root under the root's
  name; Cantella then treats them as gone from the library, not missing.
  It's never emptied by itself: after `days/0` (30 by default) Needs
  attention lists what's been waiting, to Empty (deleted for good) or
  Dismiss.
  """
  use Ecto.Schema

  import Ecto.Query

  alias Cantella.{Authorization, Repo, Settings}
  alias Cantella.Accounts.Scope
  alias Cantella.Library.{AudioFile, StorageRoot}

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
      do: Path.join(Application.fetch_env!(:cantella, :data_dir), "recycle-bin")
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

      entries =
        for file <- files do
          from = Path.join(file.storage_root.path, file.relative_path)
          to = free(Path.join([bin, file.storage_root.name, file.relative_path]))
          :ok = move(from, to)

          file
          |> Ecto.Changeset.change(
            recycled_at: now,
            missing_since: DateTime.truncate(now, :second)
          )
          |> Repo.update!()

          %{"audio_file_id" => file.id, "from" => from, "to" => to, "size" => file.size}
        end

      batch =
        Repo.insert!(%__MODULE__{
          title: Keyword.fetch!(opts, :title),
          release_id: opts[:release_id],
          download_id: opts[:download_id],
          entries: entries,
          size: entries |> Enum.map(&(&1["size"] || 0)) |> Enum.sum(),
          recycled_by_id: scope.user.id
        })

      Cantella.Catalogue.resume()
      {:ok, batch}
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

  defp move(from, to) do
    case try_move(from, to) do
      :ok ->
        :ok

      {:error, reason} ->
        raise File.RenameError,
          reason: reason,
          action: "move to the Recycle Bin",
          source: from,
          destination: to
    end
  end

  defp try_move(from, to) do
    with :ok <- File.mkdir_p(Path.dirname(to)) do
      case File.rename(from, to) do
        {:error, :exdev} ->
          with :ok <- File.cp(from, to), do: File.rm(from)

        result ->
          result
      end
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
          to = free(Path.join([bin, file.root_name, file.relative_path]))

          case try_move(file.path, to) do
            :ok -> {[%{"from" => file.path, "to" => to, "size" => file.size} | moved], failed}
            {:error, reason} -> {moved, [{file, reason} | failed]}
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

  @doc "Deletes a batch's files for good."
  def empty(%Scope{} = scope, %__MODULE__{emptied_at: nil} = batch) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      for entry <- batch.entries, do: File.rm(entry["to"])
      batch |> Ecto.Changeset.change(emptied_at: DateTime.utc_now()) |> Repo.update()
    end
  end

  def empty(%Scope{}, %__MODULE__{}), do: {:error, :already_emptied}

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
