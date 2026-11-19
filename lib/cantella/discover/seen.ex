defmodule Cantella.Discover.Seen do
  @moduledoc "An album a User has seen in Discover → New, by one of its sources' keys."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "discover_seen" do
    belongs_to :user, Cantella.Accounts.User
    field :item_type, :string
    field :item_id, :string

    timestamps(type: :utc_datetime_usec)
  end
end
