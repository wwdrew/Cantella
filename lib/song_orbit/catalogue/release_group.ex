defmodule SongOrbit.Catalogue.ReleaseGroup do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # An album across its editions (SongOrbit.Catalogue.Grouping). Its title,
  # artist and year are its earliest Release's.
  schema "release_groups" do
    field :title, :string
    belongs_to :artist, SongOrbit.Catalogue.Artist
    field :year, :integer

    has_many :releases, SongOrbit.Catalogue.Release

    timestamps(type: :utc_datetime)
  end
end
