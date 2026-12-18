defmodule Cantella.Library.ScanProblem do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "scan_problems" do
    belongs_to :scan, Cantella.Library.Scan
    # Relative to the Storage Root, made printable if the name isn't valid UTF-8.
    field :path, :string
    field :reason, :string
  end
end
