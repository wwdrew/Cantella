defmodule Cantella.Suggestions.KeptValue do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # "Keep mine": the Release's value kept over a source's, while both stay
  # as they were.
  schema "kept_values" do
    belongs_to :release, Cantella.Catalogue.Release
    field :source, :string
    field :field, :string
    field :ours, :string
    field :theirs, :string
    belongs_to :user, Cantella.Accounts.User

    timestamps(type: :utc_datetime)
  end
end
