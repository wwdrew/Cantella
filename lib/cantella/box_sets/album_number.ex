defmodule Cantella.BoxSets.AlbumNumber do
  @moduledoc """
  One album of a box set, as an Editor has confirmed its own catalogue number
  (`nil`: it has none). See `Cantella.BoxSets.Numbers`.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "box_album_numbers" do
    belongs_to :box_set, Cantella.BoxSets.BoxSet
    belongs_to :release, Cantella.Catalogue.Release
    field :catalog_number, :string
    belongs_to :user, Cantella.Accounts.User

    timestamps(type: :utc_datetime)
  end
end
