defmodule Cantella.LinkConflicts do
  @moduledoc """
  Every link the tags ask for while another is in place, for one source
  (`"discogs"` or `"musicbrainz"`): the whole list behind the Needs
  attention count, each with the Artist or Release it is about and the
  link in place, so an Editor can settle them one after another.
  """
  import Ecto.Query

  alias Cantella.{Authorization, Discogs, ExternalLink, MusicBrainz, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Artist, Release}

  @type row :: %{
          link: ExternalLink.t(),
          current: ExternalLink.t() | nil,
          type: String.t(),
          id: Ecto.UUID.t(),
          name: String.t(),
          artist_name: String.t() | nil
        }

  @doc "The conflicts for `source`, oldest first; none unless the user can edit."
  @spec list(Scope.t(), String.t()) :: [row()]
  def list(%Scope{} = scope, source) when source in ["discogs", "musicbrainz"] do
    if Authorization.can?(scope, :edit_library) do
      links =
        Repo.all(
          from l in ExternalLink,
            where: l.source == ^source and l.status == :conflict,
            order_by: l.inserted_at
        )

      releases = subjects(Release, links, "release", preload: :artist)
      artists = subjects(Artist, links, "artist", [])
      mod = if source == "discogs", do: Discogs, else: MusicBrainz

      for link <- links, row = row(link, releases, artists, mod), do: row
    else
      []
    end
  end

  defp subjects(schema, links, type, opts) do
    ids = for l <- links, l.subject_type == type, do: l.subject_id
    query = from s in schema, where: s.id in ^ids

    query = if opts[:preload], do: preload(query, ^opts[:preload]), else: query
    query |> Repo.all() |> Map.new(&{&1.id, &1})
  end

  defp row(%{subject_type: "release"} = link, releases, _artists, mod) do
    with %Release{} = r <- releases[link.subject_id] do
      %{
        link: link,
        current: mod.linked("release", r.id),
        type: "release",
        id: r.id,
        name: r.title,
        artist_name: r.artist && r.artist.name
      }
    end
  end

  defp row(%{subject_type: "artist"} = link, _releases, artists, mod) do
    with %Artist{} = a <- artists[link.subject_id] do
      %{
        link: link,
        current: mod.linked("artist", a.id),
        type: "artist",
        id: a.id,
        name: a.name,
        artist_name: nil
      }
    end
  end

  defp row(_link, _releases, _artists, _mod), do: nil
end
