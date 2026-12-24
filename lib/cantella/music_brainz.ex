defmodule Cantella.MusicBrainz do
  @moduledoc """
  MusicBrainz, switched on by `MUSICBRAINZ_CONTACT` (#66, decision 8). It
  works alone or beside Discogs; neither needs the other (ADR-0011).

  Links Releases and Artists from the MusicBrainz IDs in their tags, and
  finds the other Releases' editions from their Edition details
  (`Editions`). A link never replaces another by itself, and a rejected
  link is never made again by itself. Links only make Suggested values;
  no file changes until an Editor accepts.

  All requests go through the one `:musicbrainz` queue (`Worker`), paced
  by `Cantella.RateLimit` at one a second. Changes are broadcast on the
  `"musicbrainz"` topic.
  """

  import Ecto.Query

  alias Cantella.{ExternalLink, Repo, Settings}
  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.RateLimit.Lanes

  alias Cantella.MusicBrainz.{
    Client,
    Connection,
    DiscIds,
    Discographies,
    Editing,
    Editions,
    Facts,
    Links,
    Queries,
    Worker
  }

  @source "musicbrainz"
  @various_artists_mbid "89ad4ac3-39f7-470e-963a-56509c546377"

  ## Connection

  defdelegate contact(), to: Connection
  defdelegate configured?(), to: Connection
  defdelegate status(), to: Connection
  defdelegate queued(), to: Connection
  defdelegate failing?(), to: Connection
  defdelegate failing?(status), to: Connection
  defdelegate subscribe(), to: Connection
  defdelegate broadcast(), to: Connection

  @doc "At startup: looks for anything new to link. Waits for the next start while migrations are pending."
  def connect do
    if configured?() and migrated?(), do: queue_sweep()
    :ok
  end

  defp migrated? do
    Ecto.Migrator.migrations(Repo) |> Enum.all?(fn {status, _, _} -> status == :up end)
  end

  @doc false
  def get(path, params \\ []) do
    # Many releases share an artist: one request answers them all.
    Cantella.RequestCache.fetch({:musicbrainz, path, Enum.sort(params)}, fn ->
      result = Client.get(contact(), path, params)
      record(result)
      result
    end)
  end

  defp record(result) do
    now = DateTime.to_iso8601(DateTime.utc_now())
    before = Settings.get("musicbrainz_status", %{})

    changes =
      case result do
        {:error, :unavailable} -> %{"failing_since" => before["failing_since"] || now}
        _answered -> %{"failing_since" => nil, "last_ok_at" => now}
      end

    Settings.put("musicbrainz_status", Map.merge(before, changes))
    if before["failing_since"] != changes["failing_since"], do: Connection.broadcast()
  end

  ## Jobs

  @doc "After cataloguing: looks for new Releases and Artists to link."
  def after_cataloguing do
    if configured?(), do: queue_sweep()
    :ok
  end

  defp queue_sweep, do: queue(%{"task" => "sweep"}, "MusicBrainz · look for new links")

  @doc false
  def queue(args, label, priority \\ 0) do
    {:ok, _} =
      args
      |> Worker.new(
        meta: %{label: label},
        priority: priority,
        queue: Lanes.queue(:musicbrainz, args)
      )
      |> Oban.insert()

    :ok
  end

  @doc false
  def queue_edition(release_id, title, asked), do: Editions.queue(release_id, title, asked)

  # Its artists come from the tags and the Discogs links; nothing to add here.
  @doc false
  def link_agreed_artist(release, candidates),
    do: Cantella.MusicBrainz.Albums.link_agreed(release, candidates)

  @doc false
  def perform(%{"task" => "sweep"}), do: sweep()
  def perform(%{"task" => "link_release", "release_id" => id}), do: Links.link_release(id)
  def perform(%{"task" => "release_details", "link_id" => id}), do: Links.release_details(id)
  def perform(%{"task" => "artist_details", "link_id" => id}), do: Links.artist_details(id)

  def perform(%{"task" => "match_edition", "release_id" => id} = args),
    do: Editions.perform(id, args["asked"] == true)

  def perform(%{"task" => "review_edition", "release_id" => id}), do: Editions.review(id)

  def perform(%{"task" => "check_disc", "release_id" => id}), do: DiscIds.check(id)

  def perform(%{"task" => "discography", "artist_id" => id}), do: Discographies.refresh(id)

  def perform(%{"task" => "collaborations"}),
    do: Cantella.Catalogue.Collaborations.decide_all()

  def perform(%{"task" => "related", "artist_id" => id}),
    do: Cantella.Discover.Related.fetch(id, "musicbrainz")

  def perform(%{"task" => "cross_link", "artist_id" => id, "from" => from}),
    do: Discographies.cross_link(id, from)

  def perform(%{"task" => "versions", "release_group" => mbid}),
    do: Cantella.MusicBrainz.Versions.fetch(mbid)

  def perform(%{"task" => "refresh_due"}) do
    if configured?() and migrated?() do
      Discographies.queue_due()
      Cantella.Discover.Related.queue_due("musicbrainz")
      Cantella.Catalogue.Collaborations.queue_due()
      Cantella.Discogs.Completionist.queue_needed()
    end

    :ok
  end

  # Releases whose tags carry a MusicBrainz release ID not yet looked at,
  # Artists whose tags carry one, links not yet read, then the editions of
  # the other Releases.
  defp sweep do
    tagged =
      Repo.all(
        from r in Release,
          where: not is_nil(r.musicbrainz_id) and is_nil(r.uncatalogued_kind),
          select: {r.id, r.musicbrainz_id}
      )

    seen =
      MapSet.new(
        Repo.all(
          from l in ExternalLink,
            where: l.subject_type == "release" and l.source == @source,
            select: {l.subject_id, l.external_id}
        )
      )

    for {release_id, mbid} <- tagged, not MapSet.member?(seen, {release_id, mbid}) do
      title = Repo.one(from r in Release, where: r.id == ^release_id, select: r.title)

      queue(
        %{"task" => "link_release", "release_id" => release_id},
        "MusicBrainz · link #{title}"
      )
    end

    for artist <- tagged_artists(),
        do: Links.from_tags("artist", artist.id, artist.musicbrainz_id, artist.name)

    for link <-
          Repo.all(
            from l in ExternalLink,
              where: l.subject_type == "release" and l.source == @source and l.status == :linked,
              where: not fragment("coalesce(?->'facts', '{}') \\? 'album'", l.details)
          ),
        do:
          queue(
            %{"task" => "release_details", "link_id" => link.id},
            "MusicBrainz · read a release"
          )

    Editions.queue_unsearched(Enum.map(tagged, &elem(&1, 0)))

    for {release_id, title} <- DiscIds.unchecked(),
        do:
          queue(
            %{"task" => "check_disc", "release_id" => release_id},
            "MusicBrainz · check #{title} against its rip log",
            5
          )

    Discographies.queue_due()
    Connection.broadcast()
  end

  # Album artists whose tags carry a MusicBrainz ID with no link yet, not
  # Various Artists.
  defp tagged_artists do
    Repo.all(
      from a in Artist,
        as: :a,
        where: not is_nil(a.musicbrainz_id) and a.musicbrainz_id != ^@various_artists_mbid,
        where: exists(from r in Release, where: r.artist_id == parent_as(:a).id),
        where:
          not exists(
            from l in ExternalLink,
              where:
                l.subject_type == "artist" and l.subject_id == parent_as(:a).id and
                  l.source == @source
          )
    )
  end

  ## Linking from tags

  defdelegate details(release), to: Facts
  defdelegate facts(release), to: Facts
  defdelegate tag_values(release), to: Facts
  defdelegate enrich_tracks(assigned, facts), to: Facts
  defdelegate tagging_edits(values, track), to: Facts
  defdelegate tagging_edits(values, track, opts), to: Facts
  defdelegate link_credited_artist(artist, credits), to: Links
  defdelegate link_added_artist(scope, artist_id, mbid, name), to: Links
  defdelegate cross_link_artist(artist_id, mbid, name), to: Links
  defdelegate insert_link!(type, subject_id, id, name, status, origin), to: Links
  defdelegate insert_link!(type, subject_id, id, name, status, origin, user_id), to: Links
  defdelegate subject(type, id), to: Links

  ## Reading

  defdelegate linked(type, subject_id), to: Queries
  defdelegate conflict(type, subject_id), to: Queries
  defdelegate url(link), to: Queries
  defdelegate attention(scope), to: Queries

  ## Editing

  defdelegate add_release_link(scope, release_id, text), to: Editing
  defdelegate link_release_by_user(scope, release_id, id, name, origin), to: Editing
  defdelegate unlink(scope, link_id), to: Editing
  defdelegate resolve(scope, link_id, choice), to: Editing
  defdelegate reject_or_insert!(type, subject_id, id, name, scope), to: Editing

  @doc "Removes links whose Artist or Release is gone."
  def remove_orphans! do
    for {type, schema} <- [{"artist", Artist}, {"release", Release}] do
      Repo.delete_all(
        from l in ExternalLink,
          as: :l,
          where:
            l.source == @source and l.subject_type == ^type and
              not exists(from s in schema, where: s.id == parent_as(:l).subject_id)
      )
    end

    :ok
  end
end
