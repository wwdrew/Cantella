defmodule SongOrbit.Library.Scan do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "scans" do
    belongs_to :storage_root, SongOrbit.Library.StorageRoot
    field :status, Ecto.Enum, values: [:queued, :running, :completed, :failed], default: :queued
    field :started_at, :utc_datetime_usec
    field :finished_at, :utc_datetime
    field :files_seen, :integer, default: 0
    field :files_added, :integer, default: 0
    field :files_missing, :integer, default: 0
    field :problems_found, :integer, default: 0
    field :error, :string
    has_many :problems, SongOrbit.Library.ScanProblem

    timestamps(type: :utc_datetime)
  end
end
