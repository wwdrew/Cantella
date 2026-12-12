defmodule Cantella.BoxSets.Dismissal do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:folder, :string, autogenerate: false}
  schema "box_set_dismissals" do
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
