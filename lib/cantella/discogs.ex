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
  `Pacer`. Changes are broadcast on the `"discogs"` topic.
  """

  import Ecto.Query

  alias Cantella.{Authorization, ExternalLink, Repo, Settings}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Artist, Release, TagFields, Track}

  alias Cantella.Discogs.{
    API,
    ArtistSearch,
    Candidate,
    Checklist,
    Collection,
    Editions,
    Links,
    Queries,
    Search,
    Worker
  }

  alias Cantella.Library.AudioFile

  @pubsub Cantella.PubSub
  @topic "discogs"
  @source "discogs"
  @various_artists_mbid "89ad4ac3-39f7-470e-963a-56509c546377"

  ## Connection

  @doc "The token, or nil when Discogs isn't set up."
  def token do
    case Application.get_env(:cantella, :discogs_token) do
      token when is_binary(token) and token != "" -> token
      _ -> nil
    end
  end

  def configured?, do: token() != nil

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

  @doc """
  The connection as last seen: who the token belongs to, the last answer,
  whether it was refused, and since when Discogs hasn't answered.
  """
  def status do
    stored = Settings.get("discogs_status", %{})

    %{
      configured: configured?(),
      username: stored["username"],
      last_ok_at: API.datetime(stored["last_ok_at"]),
      failing_since: API.datetime(stored["failing_since"]),
      refused: stored["refused"] == true
    }
  end

  @doc "Discogs requests waiting to go."
  def queued do
    Repo.aggregate(
      from(j in Oban.Job,
        where: j.queue == "discogs" and j.state in ["available", "scheduled", "retryable"]
      ),
      :count
    )
  end

  @doc "Whether Admins should hear about the connection: refused, or failing for over an hour."
  def failing?(status \\ status()) do
    status.configured and
      (status.refused or
         (status.failing_since != nil and
            DateTime.diff(DateTime.utc_now(), status.failing_since) > 3600))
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
      args |> Worker.new([meta: %{label: label}, priority: priority] ++ unique) |> Oban.insert()

    :ok
  end

  @doc false
  def perform(%{"task" => "identify"}) do
    with {:ok, %{"username" => username}} <- API.get("/oauth/identity") do
      API.update_status(%{"username" => username})
      broadcast()
    end
  end

  def perform(%{"task" => "sweep"}), do: sweep()
  def perform(%{"task" => "link_release", "release_id" => id}), do: Links.link_release(id)

  def perform(%{"task" => "search", "search_id" => id} = args),
    do: ArtistSearch.search(id, args["asked"] == true)

  def perform(%{"task" => "name", "link_id" => id}), do: ArtistSearch.name_link(id)

  def perform(%{"task" => "match_edition", "release_id" => id} = args),
    do: Editions.perform(id, args["asked"] == true)

  def perform(%{"task" => "release_details", "link_id" => id}), do: release_details(id)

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
  defp queue_search(search, name, asked \\ false),
    do:
      queue(
        %{"task" => "search", "search_id" => search.id, "asked" => asked},
        "Discogs · find #{name}",
        1
      )

  # Album artists, but not Various Artists, with no Discogs link or search.
  defp unsearched_artists do
    Repo.all(
      from a in Artist,
        as: :a,
        where: is_nil(a.musicbrainz_id) or a.musicbrainz_id != ^@various_artists_mbid,
        where: exists(from r in Release, where: r.artist_id == parent_as(:a).id),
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

  @doc "Links an Artist to one of its Candidates."
  def confirm(%Scope{} = scope, candidate_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Candidate{} = candidate <- Repo.get(Candidate, candidate_id) |> Repo.preload(:search) do
      link_by_user(
        scope,
        candidate.search.artist_id,
        candidate.discogs_id,
        candidate.name,
        :confirmed
      )
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc "None of these: the Candidates are rejected and won't be suggested again."
  def dismiss(%Scope{} = scope, artist_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Search{} = search <- search_for(artist_id) do
      Repo.transaction(fn ->
        for c <- search.candidates do
          reject_or_insert!("artist", artist_id, c.discogs_id, c.name, scope)
        end

        search |> Ecto.Changeset.change(dismissed_at: DateTime.utc_now()) |> Repo.update!()
      end)

      broadcast()
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  Searches again, by `query` instead of the Artist's name when given.
  """
  def search_again(%Scope{} = scope, artist_id, query) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         :ok <- connected(),
         %Artist{} = artist <- Repo.get(Artist, artist_id) do
      query = if String.trim(query || "") == "", do: artist.name, else: String.trim(query)

      search =
        case search_for(artist_id) do
          nil -> %Search{artist_id: artist_id}
          search -> search
        end
        |> Ecto.Changeset.change(query: query, searched_at: nil, dismissed_at: nil)
        |> Repo.insert_or_update!()

      Repo.delete_all(from c in Candidate, where: c.search_id == ^search.id)
      queue_search(search, query, true)
      broadcast()
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  Links an Artist to a pasted Discogs artist link, such as
  `https://www.discogs.com/artist/123-Shining-2`. Its name comes later.
  """
  def add_artist_link(%Scope{} = scope, artist_id, text) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         :ok <- connected(),
         [_, id] <- Regex.run(~r{discogs\.com/(?:[^/\s]+/)*artist/(\d+)}, text || "") do
      with {:ok, link} <- link_by_user(scope, artist_id, id, nil, :added) do
        if link.name == nil,
          do: queue(%{"task" => "name", "link_id" => link.id}, "Discogs · name a link")

        {:ok, link}
      end
    else
      nil -> {:error, "That isn't a Discogs artist link."}
      error -> error
    end
  end

  @doc "Links an Artist an Editor added from a Discogs search (#122)."
  def link_added_artist(%Scope{} = scope, artist_id, id, name) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, link} <- link_by_user(scope, artist_id, id, name, :added),
         do: {:ok, link}
  end

  defp link_by_user(scope, artist_id, id, name, origin) do
    if linked("artist", artist_id) do
      {:error, "This Artist is already linked."}
    else
      link =
        case Repo.get_by(ExternalLink, Queries.subject("artist", artist_id) ++ [external_id: id]) do
          nil ->
            Links.insert_link!("artist", artist_id, id, name, :linked, origin, scope.user.id)

          link ->
            link
            |> Ecto.Changeset.change(
              status: :linked,
              origin: origin,
              user_id: scope.user.id,
              name: name || link.name
            )
            |> Repo.update!()
        end

      Links.linked_artist(artist_id)
      broadcast()
      {:ok, link}
    end
  end

  @doc """
  Links a Release to a pasted Discogs release link, such as
  `https://www.discogs.com/release/2131338-Shining-Blackjazz`.
  """
  def add_release_link(%Scope{} = scope, release_id, text) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         :ok <- connected(),
         [_, id] <- Regex.run(~r{discogs\.com/(?:[^/\s]+/)*release/(\d+)}, text || "") do
      link_release_by_user(scope, release_id, id, nil, :added)
    else
      nil -> {:error, "That isn't a Discogs release link."}
      error -> error
    end
  end

  @doc false
  # An Editor's link of a Release: its title, Master and Artist come after,
  # from the release itself.
  def link_release_by_user(scope, release_id, id, name, origin) do
    if linked("release", release_id) do
      {:error, "This Release is already linked."}
    else
      link =
        case Repo.get_by(
               ExternalLink,
               Queries.subject("release", release_id) ++ [external_id: id]
             ) do
          nil ->
            Links.insert_link!("release", release_id, id, name, :linked, origin, scope.user.id)

          link ->
            link
            |> Ecto.Changeset.change(
              status: :linked,
              origin: origin,
              user_id: scope.user.id,
              name: name || link.name
            )
            |> Repo.update!()
        end

      queue(%{"task" => "release_details", "link_id" => link.id}, "Discogs · read a release")
      broadcast()
      {:ok, link}
    end
  end

  defp release_details(link_id) do
    with %ExternalLink{status: :linked, subject_type: "release"} = link <-
           Repo.get(ExternalLink, link_id) do
      case API.get("/releases/#{link.external_id}") do
        {:ok, discogs} ->
          link
          |> Ecto.Changeset.change(
            name: link.name || discogs["title"],
            details:
              Map.merge(link.details, %{
                "master_id" => discogs["master_id"],
                "facts" => facts(discogs)
              })
          )
          |> Repo.update!()

          release = Repo.get(Release, link.subject_id) |> Repo.preload(:artist)
          if release, do: link_credited_artist(release.artist, discogs["artists"] || [])
          broadcast()

        {:error, :not_found} ->
          link |> Ecto.Changeset.change(status: :not_found) |> Repo.update!()
          broadcast()

        error ->
          error
      end
    else
      _ -> :ok
    end
  end

  @doc "Unlinks; the link is remembered as rejected, so nothing makes it again."
  def unlink(%Scope{} = scope, link_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %ExternalLink{status: :linked} = link <- Repo.get(ExternalLink, link_id) do
      link |> Ecto.Changeset.change(status: :rejected, user_id: scope.user.id) |> Repo.update!()
      broadcast()
    else
      %ExternalLink{} -> :ok
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  Settles a conflict: `:use` the link the tags ask for in place of the
  current one, or `:keep` the current one and reject the tags' link.
  """
  def resolve(%Scope{} = scope, link_id, choice) when choice in [:use, :keep] do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %ExternalLink{status: :conflict} = link <- Repo.get(ExternalLink, link_id) do
      Repo.transaction(fn ->
        if choice == :use do
          if current = linked(link.subject_type, link.subject_id) do
            current
            |> Ecto.Changeset.change(status: :rejected, user_id: scope.user.id)
            |> Repo.update!()
          end

          link |> Ecto.Changeset.change(status: :linked) |> Repo.update!()
          if link.subject_type == "artist", do: Checklist.queue(link.subject_id)
        else
          link
          |> Ecto.Changeset.change(status: :rejected, user_id: scope.user.id)
          |> Repo.update!()
        end
      end)

      broadcast()
    else
      nil -> {:error, :not_found}
      %ExternalLink{} -> :ok
      error -> error
    end
  end

  @doc false
  def reject_or_insert!(type, subject_id, id, name, scope) do
    case Repo.get_by(ExternalLink, Queries.subject(type, subject_id) ++ [external_id: id]) do
      nil -> Links.insert_link!(type, subject_id, id, name, :rejected, :candidate, scope.user.id)
      %ExternalLink{status: :linked} = link -> link
      link -> link |> Ecto.Changeset.change(status: :rejected) |> Repo.update!()
    end
  end

  defp connected, do: if(configured?(), do: :ok, else: {:error, "Discogs isn't connected."})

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

  ## Updates

  def subscribe, do: Phoenix.PubSub.subscribe(@pubsub, @topic)

  @doc false
  def broadcast do
    Phoenix.PubSub.broadcast(@pubsub, @topic, {:discogs, :changed})
    # Links may have changed, so may the edition covers to fetch.
    Cantella.Artwork.queue_sources_due()
    :ok
  end
end
