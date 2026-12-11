defmodule Cantella.ExternalLink do
  @moduledoc """
  An External Link: a catalogue entry's entry in an external source, such
  as Shining's artist page on Discogs. At most one is `:linked` per entry
  and source. `:rejected` ones are remembered so Cantella never links or suggests
  them again by itself, though an Editor's Search again still shows them;
  a `:conflict` is a link the tags ask for while another is in place.
  `:not_found` records an ID the source doesn't know.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "external_links" do
    field :subject_type, :string
    field :subject_id, :binary_id
    field :source, :string
    field :external_id, :string
    field :name, :string
    field :status, Ecto.Enum, values: [:linked, :rejected, :conflict, :not_found]
    # From tags, confirmed from Candidates, or added by hand; `:candidate`
    # for a Candidate rejected with "None of these"; `:matched` from a
    # Release's Edition details; `:crossed` through the other source's link
    # (MusicBrainz's Discogs links); `:disc_id` from a rip log's MusicBrainz
    # disc ID.
    field :origin, Ecto.Enum,
      values: [:tags, :confirmed, :added, :candidate, :matched, :crossed, :disc_id]

    belongs_to :user, Cantella.Accounts.User
    # What the link learned, e.g. a Discogs release's "master_id".
    field :details, :map, default: %{}

    timestamps(type: :utc_datetime_usec)
  end

  @doc "Linked subjects per `{source, subject_type}`, e.g. `{\"discogs\", \"artist\"}`."
  def linked_counts do
    import Ecto.Query

    Cantella.Repo.all(
      from l in __MODULE__,
        where: l.status == :linked,
        group_by: [l.source, l.subject_type],
        select: {{l.source, l.subject_type}, count()}
    )
    |> Map.new()
  end
end
