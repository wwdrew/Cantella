defmodule Cantella.Discover.DismissedArtist do
  @moduledoc "An artist a User isn't interested in, kept out of Discover → Related."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "discover_dismissed_artists" do
    belongs_to :user, Cantella.Accounts.User
    field :name_key, :string
    field :name, :string

    timestamps(type: :utc_datetime_usec)
  end
end
