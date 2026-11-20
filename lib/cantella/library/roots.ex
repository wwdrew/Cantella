defmodule Cantella.Library.Roots do
  @moduledoc false
  # Storage Root CRUD, access checks, and directory listing.

  import Ecto.Query
  require Logger

  alias Cantella.{Authorization, Repo, TagSnapshots}
  alias Cantella.Accounts.Scope
  alias Cantella.Library.{AudioFile, FileHistory, StorageCheck, StorageRoot}

  @pubsub Cantella.PubSub
  @storage_roots_topic "storage_roots"

  @doc false
  def attached_roots, do: from(r in StorageRoot, where: is_nil(r.detached_at))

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

    gone
    |> Enum.map(&elem(&1, 0))
    |> FileHistory.join_moves()
    |> Enum.map(& &1.storage_root_id)
    |> Enum.uniq()
    |> Enum.each(fn id ->
      id |> get_storage_root() |> Cantella.Catalogue.start_cataloguing()
    end)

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
