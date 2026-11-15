defmodule SongOrbit.Discogs.CompletionistSetting do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # A User's Completionist On or Off for the library, an Artist or a
  # Discogs Master (`subject` "" for the library). No row is Inherit.
  schema "completionist_settings" do
    belongs_to :user, SongOrbit.Accounts.User
    field :level, :string
    field :subject, :string, default: ""
    field :on, :boolean

    timestamps(type: :utc_datetime)
  end
end
