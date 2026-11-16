defmodule SongOrbit.Artwork.Check do
  @moduledoc """
  What a Release's art looks like, folder by folder, and the problems it
  has. Stale until checked again after its files or folder images change.
  """

  use Ecto.Schema

  @primary_key {:release_id, :binary_id, autogenerate: false}
  @foreign_key_type :binary_id

  schema "artwork_checks" do
    belongs_to :release, SongOrbit.Catalogue.Release, define_field: false
    # Per folder: "dir", "path", "tracks", "images" (folder images),
    # "embedded" (distinct embedded covers, with how many tracks carry each
    # and how many of those aren't marked as front) and "bare" (tracks with
    # no picture).
    field :folders, {:array, :map}, default: []
    field :problems, {:array, :string}, default: []
    field :largest, :integer
    field :signature, :string
    field :listing, :string
    field :stale, :boolean, default: true
    field :checked_at, :utc_datetime
    # The linked edition's front cover (`Sources.covers/1`), if it has one.
    field :edition, :map
    field :edition_linked, :boolean, default: false
    field :edition_differs, :boolean, default: false
    field :album_cover, :map
    field :extras, {:array, :map}, default: []
    field :kept_signature, :string
    belongs_to :kept_by, SongOrbit.Accounts.User
    field :kept_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end
end
