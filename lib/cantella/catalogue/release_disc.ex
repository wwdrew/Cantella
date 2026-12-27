defmodule Cantella.Catalogue.ReleaseDisc do
  @moduledoc """
  One disc of a Release, as an Editor has confirmed it: its own catalogue
  number and name. See `Cantella.Catalogue.Discs`.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "release_discs" do
    belongs_to :release, Cantella.Catalogue.Release
    field :number, :integer
    field :catalog_number, :string
    field :title, :string
    belongs_to :user, Cantella.Accounts.User

    timestamps(type: :utc_datetime)
  end
end
