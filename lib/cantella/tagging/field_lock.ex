defmodule Cantella.Tagging.FieldLock do
  @moduledoc "A locked field of a Release, or of one of its Tracks (#150). See `Cantella.Tagging.Locks`."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "field_locks" do
    belongs_to :release, Cantella.Catalogue.Release
    belongs_to :track, Cantella.Catalogue.Track
    field :field, :string
    field :value, :string
    belongs_to :user, Cantella.Accounts.User

    timestamps(type: :utc_datetime)
  end
end
