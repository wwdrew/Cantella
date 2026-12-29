defmodule Cantella.Library.StorageRoot do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "storage_roots" do
    field :name, :string
    field :path, :string
    # Minutes between scheduled Scans; nil means never (ADR-0004).
    field :rescan_interval, :integer, default: 360
    # Set when the root is removed; its files keep their history.
    field :detached_at, :utc_datetime
    # Its own Naming Pattern (ADR-0010); nil uses the library's.
    field :naming_pattern, :string
    # What it holds (#132): "lossless", "lossy" or "any".
    field :holds, :string, default: "any"
    # The drive the folder was on at its last good Scan (#258).
    field :device_id, :string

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

  @rescan_intervals [nil, 60, 360, 1440, 10_080]
  def rescan_intervals, do: @rescan_intervals

  # "" means never. Ecto would otherwise turn it into the field's default.
  def rescan_changeset(root, attrs) do
    attrs = if attrs["rescan_interval"] == "", do: %{"rescan_interval" => nil}, else: attrs

    root
    |> cast(attrs, [:rescan_interval], empty_values: [])
    |> validate_inclusion(:rescan_interval, @rescan_intervals)
  end

  @holds ~w(any lossless lossy)
  def holds, do: @holds

  @doc "What it holds (#132): Lossless, Lossy, or Any."
  def holds_changeset(root, attrs) do
    root
    |> cast(attrs, [:holds])
    |> validate_inclusion(:holds, @holds)
  end

  def naming_changeset(root, attrs) do
    root
    |> cast(attrs, [:naming_pattern])
    |> Cantella.Naming.validate_pattern(:naming_pattern)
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
