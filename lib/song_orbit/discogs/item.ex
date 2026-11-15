defmodule SongOrbit.Discogs.Item do
  @moduledoc """
  One entry in a Discography: a Master (an album, EP or single across its
  editions) or a release without one. `kind` and `official` come from its
  formats, a Master's from its main release; both are nil until learned.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @kinds [:album, :ep, :single, :live, :compilation, :other]
  def kinds, do: @kinds

  schema "discogs_items" do
    belongs_to :discography, SongOrbit.Discogs.Discography
    field :item_type, :string
    field :discogs_id, :string
    field :title, :string
    field :year, :integer
    field :thumb, :string
    field :main_release_id, :string
    field :kind, Ecto.Enum, values: @kinds
    field :official, :boolean
    field :classified_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end
end
