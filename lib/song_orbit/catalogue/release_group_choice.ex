defmodule SongOrbit.Catalogue.ReleaseGroupChoice do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # An Editor's "Same album as…" (same) or "Not the same album" for two
  # Releases, the lower id first. Kept when the Editor keeps it although
  # the tags disagree.
  schema "release_group_choices" do
    belongs_to :release, SongOrbit.Catalogue.Release
    belongs_to :other_release, SongOrbit.Catalogue.Release
    field :same, :boolean
    belongs_to :user, SongOrbit.Accounts.User
    field :kept_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end
end
