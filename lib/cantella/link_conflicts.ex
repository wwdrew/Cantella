defmodule Cantella.LinkConflicts do
  @moduledoc """
  Every link the tags ask for while another is in place, for one source
  (`"discogs"` or `"musicbrainz"`): the whole list behind the Needs
  attention count, each with the Artist or Release it is about and the
  link in place, so an Editor can settle them one after another.
  """
  import Ecto.Query

  alias Cantella.{Authorization, Discogs, Editions, ExternalLink, MusicBrainz, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.LinkConflicts.Compare

  @type row :: %{
          link: ExternalLink.t(),
          current: ExternalLink.t() | nil,
          type: String.t(),
          id: Ecto.UUID.t(),
          name: String.t(),
          artist_name: String.t() | nil,
          compare: map() | nil,
          albums: [String.t()],
          waiting: boolean()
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

  # Details of either release still to be read from the source.
  defp waiting?(link, current),
    do: is_nil(link.details["facts"]) or (current != nil and is_nil(current.details["facts"]))

  @doc """
  Asks the source for the details of any conflicting or linked release
  the rows lack, once each (so a release the source can't give is not
  asked for again). The page updates when they arrive.
  """
  @spec request_details(String.t(), [row()]) :: :ok
  def request_details(source, rows) do
    for %{type: "release"} = row <- rows,
        link <- Enum.filter([row.link, row.current], &(&1 && is_nil(&1.details["facts"]))),
        is_nil(link.details["facts_requested"]) do
      link
      |> Ecto.Changeset.change(details: Map.put(link.details, "facts_requested", true))
      |> Repo.update!()

      args = %{"task" => "release_details", "link_id" => link.id}

      if source == "discogs",
        do: Discogs.queue(args, "Discogs · read a release"),
        else: MusicBrainz.queue(args, "MusicBrainz · read a release")
    end

    :ok
  end

  @doc """
  The conflicts of one Release, one row per source that has one:
  `[{source, row}]`.
  """
  @spec for_release(Release.t()) :: [{String.t(), row()}]
  def for_release(%Release{} = release) do
    release = Repo.preload(release, :artist)

    for {source, mod} <- [{"discogs", Discogs}, {"musicbrainz", MusicBrainz}],
        link = mod.conflict("release", release.id),
        link != nil do
      releases = %{release.id => release}
      {source, row(link, releases, %{}, mod)}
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
      current = mod.linked("release", r.id)
      compare = Compare.build(Editions.ours(r), link, current)

      %{
        link: link,
        current: current,
        type: "release",
        id: r.id,
        name: r.title,
        artist_name: r.artist && r.artist.name,
        compare: compare,
        albums: [],
        waiting: waiting?(link, current)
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
        artist_name: nil,
        compare: nil,
        albums:
          Repo.all(
            from r in Release,
              where: r.artist_id == ^a.id,
              select: r.title,
              order_by: r.title,
              limit: 8
          ),
        waiting: false
      }
    end
  end

  defp row(_link, _releases, _artists, _mod), do: nil
end
