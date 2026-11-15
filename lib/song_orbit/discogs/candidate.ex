defmodule SongOrbit.Discogs.Candidate do
  @moduledoc """
  A Discogs artist that might be an Artist, waiting for an Editor to
  confirm it. `overlap` counts the Artist's Releases whose titles appear
  in its discography.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "discogs_candidates" do
    belongs_to :search, SongOrbit.Discogs.Search
    field :discogs_id, :string
    field :name, :string
    field :profile, :string
    field :image_url, :string
    field :overlap, :integer, default: 0
    field :position, :integer
    # Set when this was rejected before (:unlinked or :none_of_these); an
    # Editor's Search again still shows it.
    field :rejection, :any, virtual: true

    timestamps(type: :utc_datetime_usec)
  end
end
