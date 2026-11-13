defmodule SongOrbit.Library.ScanProblem do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "scan_problems" do
    belongs_to :scan, SongOrbit.Library.Scan
    # Relative to the Storage Root, made printable if the name isn't valid UTF-8.
    field :path, :string
    field :reason, :string
  end
end
