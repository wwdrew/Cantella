defmodule Cantella.Discogs do
  @moduledoc """
  Discogs, connected with the `DISCOGS_TOKEN` personal access token
  (ADR-0008). Links Releases and their Artists from Discogs release IDs in
  tags, finds the other Releases' editions from their Edition details
  (`Editions`), and finds Candidates for the other Artists for an Editor
  to confirm. An Artist is never linked from a search alone, a link never
  replaces another by itself, and a rejected link is never made again by
  itself.

  All requests go through the one `:discogs` queue (`Worker`), paced by
  `Cantella.RateLimit`. Changes are broadcast on the `"discogs"` topic.
  """

  import Ecto.Query

  alias Cantella.{Authorization, ExternalLink, Repo}
  alias Cantella.Catalogue.{Artist, ArtistSplit, ArtistSplitMember, Release, TagFields, Track}

  alias Cantella.Discogs.{
    API,
    ArtistSearch,
    Checklist,
    Collection,
    Connection,
    Editing,
    Editions,
    Links,
    Queries,
    Search,
    Worker
  }

  alias Cantella.Library.AudioFile
  alias Cantella.RateLimit.Lanes

  @source "discogs"
  @various_artists_mbid "89ad4ac3-39f7-470e-963a-56509c546377"

  ## Connection

  defdelegate token(), to: Connection
  defdelegate configured?(), to: Connection
  defdelegate status(), to: Connection
  defdelegate queued(), to: Connection
  defdelegate failing?(), to: Connection
  defdelegate failing?(status), to: Connection
  defdelegate subscribe(), to: Connection
  defdelegate broadcast(), to: Connection

  @doc """
  At startup: forgets a refusal (the token may have changed), checks who
  the token belongs to, and looks for anything new to link. Waits for
  the next start while migrations are pending.
  """
  def connect do
    if configured?() and migrated?() do
      API.update_status(%{"refused" => false})
      queue(%{"task" => "identify"}, "Discogs · check the connection")
      queue_sweep()
    end

    :ok
  end

  # A server started before `mix ecto.migrate` would fail on missing tables.
  defp migrated? do
    Ecto.Migrator.migrations(Repo) |> Enum.all?(fn {status, _, _} -> status == :up end)
  end

  defdelegate get(path), to: API
  defdelegate get(path, params), to: API
  defdelegate get(path, params, opts), to: API

  ## Jobs

  @doc "After cataloguing: looks for new Releases and Artists to link."
  def after_cataloguing do
    if configured?(), do: queue_sweep()
    :ok
  end

  @doc false
  def queue_edition(release_id, title, asked), do: Editions.queue(release_id, title, asked)

  @doc false
  defdelegate link_agreed_artist(release, candidates), to: Editions

  defp queue_sweep, do: queue(%{"task" => "sweep"}, "Discogs · look for new links")

  # Linking from tags goes before searches, so an Artist the tags link is
  # never searched for.
  @doc false
  def queue(args, label, priority \\ 0, opts \\ []) do
    unique =
      if opts[:unique],
        do: [
          unique: [period: :infinity, states: [:available, :scheduled, :executing, :retryable]]
        ],
        else: []

    {:ok, _} =
      args
      |> Worker.new(
        [meta: %{label: label}, priority: priority, queue: Lanes.queue(:discogs, args)] ++
          unique
      )
      |> Oban.insert()

    :ok
  end

  @doc false
  def perform(%{"task" => "identify"}) do
    with {:ok, %{"username" => username}} <- API.get("/oauth/identity") do
      API.update_status(%{"username" => username})
      Connection.broadcast()
    end
  end

  def perform(%{"task" => "sweep"}), do: sweep()
  def perform(%{"task" => "link_release", "release_id" => id}), do: Links.link_release(id)

  def perform(%{"task" => "search", "search_id" => id} = args),
    do: ArtistSearch.search(id, args["asked"] == true)

  def perform(%{"task" => "name", "link_id" => id}), do: ArtistSearch.name_link(id)

  def perform(%{"task" => "match_edition", "release_id" => id} = args),
    do: Editions.perform(id, args["asked"] == true)

  def perform(%{"task" => "release_details", "link_id" => id}), do: Editing.release_details(id)
  def perform(%{"task" => "artist_details", "link_id" => id}), do: Editing.artist_details(id)

  def perform(%{"task" => "master_link", "release_id" => id, "master_id" => master}),
    do: Cantella.Discogs.Masters.perform(id, master)

  def perform(%{"task" => "versions", "master_id" => id}),
    do: Cantella.Discogs.Completionist.fetch(id)

  def perform(%{"task" => "discography", "artist_id" => id}), do: Checklist.refresh(id)
  def perform(%{"task" => "collection", "user_id" => id}), do: Collection.refresh(id)

  def perform(%{"task" => "related", "artist_id" => id}),
    do: Cantella.Discover.Related.fetch(id, "discogs")

  def perform(%{"task" => "refresh_due"}) do
    if configured?() and migrated?() do
      Checklist.queue_due()
      Cantella.Discover.Related.queue_due("discogs")
      Cantella.Discogs.Completionist.queue_needed()
      Collection.queue_due()
    end

    :ok
  end

  # Releases whose files carry a Discogs ID not yet looked at, then Artists
  # never searched for, then the editions of the other Releases.
  defp sweep do
    tagged =
      Repo.all(
        from f in AudioFile,
          join: t in Track,
          on: f.track_id == t.id,
          join: r in Release,
          on: r.id == t.release_id,
          where: is_nil(f.missing_since) and fragment("?::text ILIKE '%discogs%'", f.tags),
          # Uncatalogued Releases are never linked to an edition (#48).
          where: is_nil(r.uncatalogued_kind),
          select: {t.release_id, f.tags}
      )
      |> Enum.group_by(&elem(&1, 0), &TagFields.discogs_release_id(elem(&1, 1)))

    seen =
      Repo.all(
        from l in ExternalLink,
          where: l.subject_type == "release" and l.source == @source,
          select: {l.subject_id, l.external_id}
      )
      |> MapSet.new()

    for {release_id, ids} <- tagged,
        [id] <- [ids |> Enum.reject(&is_nil/1) |> Enum.uniq()],
        not MapSet.member?(seen, {release_id, id}) do
      title = Repo.one(from r in Release, where: r.id == ^release_id, select: r.title)

      queue(
        %{"task" => "link_release", "release_id" => release_id},
        "Discogs · link #{title}"
      )
    end

    for artist <- unsearched_artists() do
      Repo.insert!(%Search{artist_id: artist.id, query: artist.name})
    end

    # Including any whose job was lost.
    for search <- Repo.all(from s in Search, where: is_nil(s.searched_at), preload: :artist) do
      queue_search(search, search.artist.name)
    end

    # Release links from before Cantella kept what Discogs says of them.
    for link <-
          Repo.all(
            from l in ExternalLink,
              where: l.subject_type == "release" and l.source == @source and l.status == :linked,
              where: not fragment("coalesce(?->'facts', '{}') \\? 'album'", l.details)
          ),
        do:
          queue(%{"task" => "release_details", "link_id" => link.id}, "Discogs · read a release")

    # A Master ID alone doesn't say which edition.
    Editions.queue_unsearched(for {id, ids} <- tagged, Enum.any?(ids), do: id)
    :ok
  end

  # `asked`: an Editor's Search again, which shows rejected entries too.
  @doc false
  def queue_search(search, name, asked \\ false),
    do:
      queue(
        %{"task" => "search", "search_id" => search.id, "asked" => asked},
        "Discogs · find #{name}",
        1
      )

  # Album artists, and the artists in a split credit (#177), but not
  # Various Artists nor the split credits themselves, with no Discogs link
  # or search.
  defp unsearched_artists do
    Repo.all(
      from a in Artist,
        as: :a,
        where: is_nil(a.musicbrainz_id) or a.musicbrainz_id != ^@various_artists_mbid,
        where:
          exists(from r in Release, where: r.artist_id == parent_as(:a).id) or
            exists(
              from m in ArtistSplitMember,
                join: s in ArtistSplit,
                on: s.artist_id == m.split_id and s.status == :split,
                where: m.member_id == parent_as(:a).id
            ),
        where:
          not exists(
            from s in ArtistSplit, where: s.artist_id == parent_as(:a).id and s.status == :split
          ),
        where: not exists(from s in Search, where: s.artist_id == parent_as(:a).id),
        where:
          not exists(
            from l in ExternalLink,
              where:
                l.subject_type == "artist" and l.subject_id == parent_as(:a).id and
                  l.source == @source and l.status == :linked
          ),
        order_by: a.name
    )
  end

  defdelegate facts(release), to: Cantella.Discogs.Facts
  defdelegate credit(artists), to: Cantella.Discogs.Facts

  ## Linking from tags

  defdelegate tagged_release_id(release_id), to: Links
  defdelegate link_credited_artist(artist, credits), to: Links
  defdelegate cross_link_artist(artist_id, id), to: Links
  defdelegate name_key(name), to: Links

  defdelegate image(url), to: ArtistSearch

  ## Reading

  defdelegate linked(type, subject_id), to: Queries
  defdelegate conflict(type, subject_id), to: Queries
  defdelegate search_for(artist_id), to: Queries
  defdelegate url(link), to: Queries
  defdelegate waiting(scope), to: Queries

  @doc """
  When a Release's tags name a Discogs release that was unlinked, that
  link; otherwise nil.
  """
  def unlinked_tag_id(release_id) do
    with {:ok, id} <- tagged_release_id(release_id),
         %ExternalLink{status: :rejected} = link <-
           Repo.get_by(ExternalLink, Queries.subject("release", release_id) ++ [external_id: id]) do
      link
    else
      _ -> nil
    end
  end

  @doc """
  What needs attention: Artists with Candidates waiting, Releases whose
  edition waits for an Editor, links the tags ask for while another is in
  place, and (for Admins) a failing connection.
  """
  def attention(scope) do
    can_edit = Authorization.can?(scope, :edit_library)

    waiting =
      if can_edit, do: Repo.all(from [s, a] in Queries.waiting_query(), select: a), else: []

    conflicts =
      if can_edit,
        do:
          Repo.all(
            from l in ExternalLink,
              where: l.source == @source and l.status == :conflict,
              order_by: l.inserted_at
          ),
        else: []

    editions = if can_edit, do: Cantella.Editions.attention(@source), else: []

    %{
      candidates: %{count: length(waiting), examples: Enum.take(waiting, 3)},
      editions: %{count: length(editions), examples: Enum.take(editions, 3)},
      conflicts: %{count: length(conflicts), examples: Enum.take(conflicts, 3)},
      failing: Authorization.can?(scope, :manage_settings) and failing?()
    }
  end

  ## Editing

  defdelegate confirm(scope, candidate_id), to: Editing
  defdelegate dismiss(scope, artist_id), to: Editing
  defdelegate search_again(scope, artist_id, query), to: Editing
  defdelegate add_artist_link(scope, artist_id, text), to: Editing
  defdelegate link_added_artist(scope, artist_id, id, name), to: Editing
  defdelegate add_release_link(scope, release_id, text), to: Editing
  defdelegate link_release_by_user(scope, release_id, id, name, origin), to: Editing
  defdelegate unlink(scope, link_id), to: Editing
  defdelegate resolve(scope, link_id, choice), to: Editing
  defdelegate reject_or_insert!(type, subject_id, id, name, scope), to: Editing

  @doc "Removes links and searches whose Artist or Release is gone."
  def remove_orphans! do
    for {type, schema} <- [{"artist", Artist}, {"release", Release}] do
      Repo.delete_all(
        from l in ExternalLink,
          as: :l,
          where:
            l.subject_type == ^type and
              not exists(from s in schema, where: s.id == parent_as(:l).subject_id)
      )
    end

    :ok
  end
end
