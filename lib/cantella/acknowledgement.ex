defmodule Cantella.Acknowledgement do
  @moduledoc """
  One kind of problem on one Release that an Editor has looked at and said is
  fine as it is (`Cantella.Severity.Releases`). Anything else, or anything
  new, on the album still shows.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "acknowledgements" do
    belongs_to :release, Cantella.Catalogue.Release
    field :kind, :string
    belongs_to :user, Cantella.Accounts.User

    timestamps(type: :utc_datetime)
  end
end
