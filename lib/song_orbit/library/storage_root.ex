defmodule SongOrbit.Library.StorageRoot do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "storage_roots" do
    field :name, :string
    field :path, :string

    timestamps(type: :utc_datetime)
  end

  def create_changeset(root, attrs) do
    root
    |> cast(attrs, [:name, :path])
    |> validate_name()
    |> validate_required([:path])
    |> update_change(:path, &normalise_path/1)
    |> validate_change(:path, fn :path, path ->
      cond do
        Path.type(path) != :absolute -> [path: "must be an absolute path"]
        path == "/" -> [path: "can't be the filesystem root"]
        true -> []
      end
    end)
    |> unique_constraint(:path)
  end

  @doc "Only the name can change; moving a root with history needs its own workflow."
  def rename_changeset(root, attrs) do
    root
    |> cast(attrs, [:name])
    |> validate_name()
  end

  defp validate_name(changeset) do
    changeset
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 80)
    |> unique_constraint(:name)
  end

  # "/music/" and "/music/./a/.." are the same root as "/music".
  defp normalise_path(path) do
    path = String.trim(path)
    if Path.type(path) == :absolute, do: Path.expand(path), else: path
  end
end
