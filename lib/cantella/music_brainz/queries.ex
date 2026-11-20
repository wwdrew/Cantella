defmodule Cantella.MusicBrainz.Queries do
  @moduledoc false
  # Linked / conflict lookups, URLs, and Needs-attention for MusicBrainz.

  import Ecto.Query

  alias Cantella.{Authorization, ExternalLink, Repo}
  alias Cantella.MusicBrainz.Connection

  @source "musicbrainz"

  @doc "The MusicBrainz link in place for an Artist (`\"artist\"`) or Release (`\"release\"`)."
  def linked(type, subject_id),
    do:
      Repo.one(
        from l in ExternalLink,
          where: ^subject(type, subject_id),
          where: l.status == :linked,
          preload: :user
      )

  @doc "A link the tags ask for while another is in place."
  def conflict(type, subject_id),
    do:
      Repo.one(
        from l in ExternalLink,
          where: ^subject(type, subject_id),
          where: l.status == :conflict,
          limit: 1
      )

  @doc "A MusicBrainz page for a link or edition Candidate."
  def url(%ExternalLink{subject_type: type, external_id: id}),
    do: "https://musicbrainz.org/#{type}/#{id}"

  def url(%Cantella.Editions.Candidate{external_id: id}),
    do: "https://musicbrainz.org/release/#{id}"

  @doc """
  What needs attention: Releases whose edition waits for an Editor, links
  the tags ask for while another is in place, and (for Admins) a failing
  connection.
  """
  def attention(scope) do
    can_edit = Authorization.can?(scope, :edit_library)
    editions = if can_edit, do: Cantella.Editions.attention(@source), else: []

    conflicts =
      if can_edit,
        do:
          Repo.all(
            from l in ExternalLink,
              where: l.source == @source and l.status == :conflict,
              order_by: l.inserted_at
          ),
        else: []

    %{
      editions: %{count: length(editions), examples: Enum.take(editions, 3)},
      conflicts: %{count: length(conflicts), examples: Enum.take(conflicts, 3)},
      failing: Authorization.can?(scope, :manage_settings) and Connection.failing?()
    }
  end

  defp subject(type, id), do: [subject_type: type, subject_id: id, source: @source]
end
