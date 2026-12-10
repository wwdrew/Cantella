defmodule Cantella.Catalogue.ArtistNotDuplicate do
  @moduledoc "A name an Editor said belongs to more than one real Artist."
  use Ecto.Schema

  @primary_key {:name_key, :string, autogenerate: false}

  schema "artist_not_duplicates" do
    timestamps(updated_at: false, type: :utc_datetime)
  end
end
