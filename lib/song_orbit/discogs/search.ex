defmodule SongOrbit.Discogs.Search do
  @moduledoc "A Discogs artist search for one Artist, and the Candidates it found."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "discogs_searches" do
    belongs_to :artist, SongOrbit.Catalogue.Artist
    field :query, :string
    # Nil while it waits to run.
    field :searched_at, :utc_datetime_usec
    # "None of these".
    field :dismissed_at, :utc_datetime_usec
    has_many :candidates, SongOrbit.Discogs.Candidate, preload_order: [asc: :position]

    timestamps(type: :utc_datetime_usec)
  end
end
