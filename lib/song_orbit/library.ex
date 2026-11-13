defmodule SongOrbit.Library do
  @moduledoc """
  The managed music library: Storage Roots and, later, the Audio Files in them.
  """

  import Ecto.Query

  alias SongOrbit.{Authorization, Repo}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Library.{StorageCheck, StorageRoot}

  ## Storage Roots

  def list_storage_roots(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok, Repo.all(from r in StorageRoot, order_by: r.name)}
    end
  end

  def get_storage_root!(id), do: Repo.get!(StorageRoot, id)

  def change_storage_root(root \\ %StorageRoot{}, attrs \\ %{}),
    do: StorageRoot.create_changeset(root, attrs)

  @doc """
  Adds a Storage Root. The directory must be readable; a read-only one is
  allowed (see `check_storage_root/1`). Roots may not overlap, or files would
  be managed twice.
  """
  def create_storage_root(%Scope{} = scope, attrs) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      changeset =
        %StorageRoot{}
        |> StorageRoot.create_changeset(attrs)
        |> validate_readable()
        |> validate_no_overlap()

      Repo.insert(changeset)
    end
  end

  def rename_storage_root(%Scope{} = scope, %StorageRoot{} = root, attrs) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      root |> StorageRoot.rename_changeset(attrs) |> Repo.update()
    end
  end

  @doc "Stops managing a Storage Root. Never touches files on disk."
  def delete_storage_root(%Scope{} = scope, %StorageRoot{} = root) do
    with :ok <- Authorization.authorize(scope, :manage_storage_roots) do
      Repo.delete(root)
    end
  end

  @doc "What SongOrbit can currently do in this Storage Root. Touches the filesystem."
  def check_storage_root(%StorageRoot{path: path}), do: StorageCheck.check(path)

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
        from r in StorageRoot,
          where:
            r.path != ^path and
              (fragment("starts_with(?, ? || '/')", ^path, r.path) or
                 fragment("starts_with(?, ? || '/')", r.path, ^path)),
          limit: 1
      )

    if clash,
      do:
        Ecto.Changeset.add_error(changeset, :path, "overlaps the Storage Root \"#{clash.name}\""),
      else: changeset
  end
end
