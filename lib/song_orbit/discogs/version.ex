defmodule SongOrbit.Discogs.Version do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # One official version of a Discogs Master: an edition to own.
  schema "discogs_versions" do
    belongs_to :list, SongOrbit.Discogs.VersionList
    field :discogs_id, :string
    field :title, :string
    field :year, :integer
    field :country, :string
    field :formats, {:array, :string}, default: []
    field :label, :string
    field :catno, :string
    field :thumb, :string
    field :position, :integer
  end
end
