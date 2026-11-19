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

  alias Cantella.{Authorization, Catalogue, ExternalLink, Repo, Settings}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Artist, Release, TagFields, Track}
  alias Cantella.Discogs.{Candidate, Checklist, Client, Collection, Editions, Search, Worker}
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
      update_status(%{"refused" => false})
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
      last_ok_at: datetime(stored["last_ok_at"]),
      failing_since: datetime(stored["failing_since"]),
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

  @doc false
  def get(path, params \\ [], opts \\ []), do: request(path, params, opts)

  # A refusal is retried at most every five minutes, without asking Discogs
  # in between.
  defp request(path, params \\ [], opts \\ []) do
    status = Settings.get("discogs_status", %{})
    checked = datetime(status["checked_at"])

    if (status["refused"] == true and checked) &&
         DateTime.diff(DateTime.utc_now(), checked) < 300 do
      {:error, :refused}
    else
      result = Client.get(token(), path, params, opts)
      record(result)
      result
    end
  end

  defp record(result) do
    now = DateTime.to_iso8601(DateTime.utc_now())
    before = Settings.get("discogs_status", %{})

    changes =
      case result do
        {:error, :refused} ->
          %{"refused" => true, "failing_since" => before["failing_since"] || now}

        {:error, :unavailable} ->
          %{"failing_since" => before["failing_since"] || now}

        _answered ->
          %{"refused" => false, "failing_since" => nil, "last_ok_at" => now}
      end

    update_status(Map.put(changes, "checked_at", now))

    if Map.take(before, ["refused", "failing_since"]) !=
         Map.take(Settings.get("discogs_status"), ["refused", "failing_since"]),
       do: broadcast()
  end

  defp update_status(changes),
    do: Settings.put("discogs_status", Map.merge(Settings.get("discogs_status", %{}), changes))

  defp datetime(nil), do: nil

  defp datetime(iso) do
    {:ok, dt, _} = DateTime.from_iso8601(iso)
    dt
  end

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
    with {:ok, %{"username" => username}} <- request("/oauth/identity") do
      update_status(%{"username" => username})
      broadcast()
    end
  end

  def perform(%{"task" => "sweep"}), do: sweep()
  def perform(%{"task" => "link_release", "release_id" => id}), do: link_release(id)

  def perform(%{"task" => "search", "search_id" => id} = args),
    do: search(id, args["asked"] == true)

  def perform(%{"task" => "name", "link_id" => id}), do: name_link(id)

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

  ## Linking from tags

  @doc """
  The Discogs release ID a Release's present files carry: `{:ok, id}`,
  `:none`, or `:disagree` when files give different ones.
  """
  def tagged_release_id(release_id) do
    Repo.all(
      from f in AudioFile,
        join: t in Track,
        on: f.track_id == t.id,
        where: t.release_id == ^release_id and is_nil(f.missing_since),
        select: f.tags
    )
    |> Enum.map(&TagFields.discogs_release_id/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> case do
      [] -> :none
      [id] -> {:ok, id}
      _ -> :disagree
    end
  end

  defp link_release(release_id) do
    with %Release{} = release <- Repo.get(Release, release_id) |> Repo.preload(:artist),
         {:ok, id} <- tagged_release_id(release_id),
         nil <- Repo.get_by(ExternalLink, subject("release", release_id) ++ [external_id: id]) do
      case request("/releases/#{id}") do
        {:ok, discogs} ->
          from_tags("release", release.id, id, discogs["title"], %{
            "master_id" => discogs["master_id"],
            "facts" => facts(discogs)
          })

          link_credited_artist(release.artist, discogs["artists"] || [])
          broadcast()

        {:error, :not_found} ->
          insert_link!("release", release.id, id, nil, :not_found, :tags)
          :ok

        error ->
          error
      end
    else
      _ -> :ok
    end
  end

  @doc false
  # What a Discogs release says of a Release, as standard tags hold it:
  # its first label and catalogue number, barcode, media, country code,
  # Master, title, credited artist, date and tracklist. Unknown values are
  # left out.
  def facts(release) do
    label = List.first(release["labels"] || []) || %{}

    barcode =
      for(
        %{"type" => "Barcode", "value" => value} <- release["identifiers"] || [],
        digits = String.replace(value, ~r/\D/, ""),
        String.length(digits) in 8..14,
        do: digits
      )
      |> List.first()

    %{
      "label" => label["name"] && String.replace(label["name"], ~r/\s*\(\d+\)$/, ""),
      "catalog_number" =>
        if(String.downcase(label["catno"] || "none") != "none", do: label["catno"]),
      "barcode" => barcode,
      "media" => media_tag(List.first(release["formats"] || [])),
      "country" => Cantella.Countries.code(release["country"]),
      "master_id" => if(release["master_id"] not in [nil, 0], do: "#{release["master_id"]}"),
      "album" => release["title"],
      "album_artist" => credit(release["artists"]),
      "date" => date(release["released"]),
      "tracks" => tracklist(release["tracklist"], credit(release["artists"]))
    }
    |> Map.reject(fn {_field, value} -> value in [nil, "", []] end)
  end

  @doc false
  # Discogs credits as a tag gives them: "Shining (2)" is "Shining", an
  # artist name variation stands, and joins ("&", ",") sit between.
  def credit(nil), do: nil
  def credit([]), do: nil

  def credit(artists) do
    artists
    |> Enum.map_join(fn artist ->
      name =
        if artist["anv"] in [nil, ""],
          do: String.replace(artist["name"] || "", ~r/\s*\(\d+\)$/, ""),
          else: artist["anv"]

      name <>
        case artist["join"] do
          join when join in [nil, ""] -> ""
          "," -> ", "
          join -> " #{join} "
        end
    end)
    |> String.trim()
  end

  # "2010-01-18", "2010-01-00" or "2010".
  defp date(nil), do: nil

  defp date(released) do
    case String.replace(released, ~r/(-00)+$/, "") do
      "" -> nil
      "0" -> nil
      date -> date
    end
  end

  # The tracks in order, each with its disc and number on that disc: a
  # position of "2-3" is disc 2, and vinyl sides ("A1", "B2") count on.
  defp tracklist(nil, _artist), do: []

  defp tracklist(tracklist, artist) do
    tracklist
    |> Enum.filter(&(&1["type_"] in [nil, "track"]))
    |> Enum.map(fn track ->
      disc =
        case Regex.run(~r/^(?:CD|DVD)?(\d+)[-.]\d+$/i, track["position"] || "") do
          [_, disc] -> String.to_integer(disc)
          nil -> 1
        end

      {disc, track}
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort()
    |> Enum.flat_map(fn {disc, tracks} ->
      tracks
      |> Enum.with_index(1)
      |> Enum.map(fn {track, number} ->
        %{
          "disc" => disc,
          "number" => number,
          "title" => track["title"],
          "artist" => credit(track["artists"]) || artist
        }
      end)
    end)
  end

  # Discogs format names as Picard writes MEDIA.
  defp media_tag(%{"name" => "File"}), do: "Digital Media"
  defp media_tag(%{"name" => "CDr"}), do: "CD-R"
  defp media_tag(%{"name" => name}) when is_binary(name), do: name
  defp media_tag(_format), do: nil

  @doc false
  # Links the Release's Artist to the Discogs release's credited artist of
  # the same name, unless that was already looked at.
  def link_credited_artist(nil, _credits), do: :ok
  def link_credited_artist(%Artist{musicbrainz_id: @various_artists_mbid}, _credits), do: :ok

  def link_credited_artist(artist, credits) do
    case Enum.find(credits, &(name_key(&1["name"]) == name_key(artist.name))) do
      %{"id" => id, "name" => name} ->
        unless Repo.get_by(ExternalLink, subject("artist", artist.id) ++ [external_id: "#{id}"]),
          do: from_tags("artist", artist.id, "#{id}", name)

      nil ->
        :ok
    end
  end

  # Linked, or a conflict when something else already is.
  defp from_tags(type, subject_id, id, name, details \\ %{}) do
    status = if linked(type, subject_id), do: :conflict, else: :linked
    link = insert_link!(type, subject_id, id, name, status, :tags)
    link = link |> Ecto.Changeset.change(details: details) |> Repo.update!()
    if type == "artist" and status == :linked, do: linked_artist(subject_id)
    link
  end

  defp insert_link!(type, subject_id, id, name, status, origin, user_id \\ nil) do
    Repo.insert!(%ExternalLink{
      subject_type: type,
      subject_id: subject_id,
      source: @source,
      external_id: id,
      name: name,
      status: status,
      origin: origin,
      user_id: user_id
    })
  end

  # A newly linked Artist's Discography, and its MusicBrainz side.
  defp linked_artist(artist_id) do
    Checklist.queue(artist_id)
    Cantella.MusicBrainz.Discographies.queue_cross_link(artist_id, "discogs")
  end

  @doc false
  # Links an Artist through MusicBrainz's side, unless it's linked or this
  # artist was turned down. Its name comes later.
  def cross_link_artist(artist_id, id) do
    unless linked("artist", artist_id) ||
             Repo.get_by(ExternalLink, subject("artist", artist_id) ++ [external_id: id]) do
      link = insert_link!("artist", artist_id, id, nil, :linked, :crossed)
      queue(%{"task" => "name", "link_id" => link.id}, "Discogs · name a link")
      Checklist.queue(artist_id)
      broadcast()
    end

    :ok
  end

  @doc """
  How Discogs names compare: without its "(2)" disambiguation, then as
  catalogue names, ignoring punctuation. "Shining (2)" is "Shining".
  """
  def name_key(nil), do: ""

  def name_key(name) do
    name
    |> String.replace(~r/\s*\(\d+\)\s*$/, "")
    |> Catalogue.key()
    |> String.replace(~r/[^\p{L}\p{N}\s]/u, "")
    |> Catalogue.key()
  end

  ## Searching

  # Cantella's own searches leave out what was rejected; a search an
  # Editor asks for shows it too, listed last.
  defp search(search_id, asked) do
    with %Search{} = search <- Repo.get(Search, search_id) |> Repo.preload(:artist),
         nil <- linked("artist", search.artist_id) do
      rejected = rejected_ids(search.artist_id)

      with {:ok, %{"results" => results}} <-
             request("/database/search", q: search.query, type: "artist", per_page: 10),
           results =
             results
             |> Enum.reject(&(not asked and "#{&1["id"]}" in rejected))
             |> Enum.take(5),
           {:ok, candidates} <- describe(results, search) do
        Repo.transaction(fn ->
          Repo.delete_all(from c in Candidate, where: c.search_id == ^search.id)

          candidates
          |> Enum.with_index()
          |> Enum.sort_by(fn {c, i} -> {c.discogs_id in rejected, -c.overlap, i} end)
          |> Enum.with_index()
          |> Enum.each(fn {{c, _}, position} ->
            Repo.insert!(%{c | search_id: search.id, position: position})
          end)

          search |> Ecto.Changeset.change(searched_at: DateTime.utc_now()) |> Repo.update!()
        end)

        broadcast()
      end
    else
      %ExternalLink{} = _linked ->
        Repo.update_all(from(s in Search, where: s.id == ^search_id),
          set: [searched_at: DateTime.utc_now()]
        )

        :ok

      nil ->
        :ok
    end
  end

  # Each result's profile, and how many of the Artist's Release titles it
  # has. Titles are looked up once each, covering every result: Discogs
  # names a release "Shining (2) - Blackjazz", so the credited name says
  # which Shining it's by.
  defp describe(results, search) do
    titles =
      Repo.all(from r in Release, where: r.artist_id == ^search.artist_id, select: r.title)
      |> Enum.uniq_by(&name_key/1)

    with {:ok, credited} <- credited_titles(titles, search.query) do
      Enum.reduce_while(results, {:ok, []}, fn result, {:ok, acc} ->
        case request("/artists/#{result["id"]}") do
          {:ok, details} ->
            name = details["name"] || result["title"]

            candidate = %Candidate{
              discogs_id: "#{result["id"]}",
              name: name,
              profile: profile(details["profile"]),
              image_url: image(result["thumb"]) || image(result["cover_image"]),
              overlap: Enum.count(titles, &MapSet.member?(credited, {key(name), name_key(&1)}))
            }

            {:cont, {:ok, acc ++ [candidate]}}

          {:error, :not_found} ->
            {:cont, {:ok, acc}}

          error ->
            {:halt, error}
        end
      end)
    end
  end

  # {credited artist, title} for every Discogs release or master matching
  # one of `titles` by an artist matching `query`.
  defp credited_titles(titles, query) do
    Enum.reduce_while(titles, {:ok, MapSet.new()}, fn title, {:ok, acc} ->
      case request("/database/search", release_title: title, artist: query, per_page: 50) do
        {:ok, %{"results" => results}} ->
          found =
            for %{"type" => type, "title" => full} <- results,
                type in ["master", "release"],
                [artist, title] <- [String.split(full, " - ", parts: 2)],
                do: {key(artist), name_key(title)}

          {:cont, {:ok, MapSet.union(acc, MapSet.new(found))}}

        {:ok, _other} ->
          {:cont, {:ok, acc}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp key(name), do: Catalogue.key(name)

  # Discogs markup: [a=Name] and [l=Label] keep their names; [a123] goes.
  defp profile(nil), do: nil

  defp profile(text) do
    text
    |> String.replace(~r/\[[a-z]=([^\]]+)\]/, "\\1")
    |> String.replace(~r/\[\/?[a-z]*\d*\]/, "")
    |> String.split()
    |> Enum.join(" ")
    |> String.slice(0, 280)
    |> case do
      "" -> nil
      text -> text
    end
  end

  @doc false
  def image(url) when is_binary(url) and url != "" do
    unless String.ends_with?(url, "spacer.gif"), do: url
  end

  def image(_), do: nil

  defp name_link(link_id) do
    with %ExternalLink{status: :linked, name: nil} = link <- Repo.get(ExternalLink, link_id) do
      case request("/artists/#{link.external_id}") do
        {:ok, %{"name" => name}} ->
          link |> Ecto.Changeset.change(name: name) |> Repo.update!()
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

  ## Reading

  @doc "The Discogs link in place for an Artist (`\"artist\"`) or Release (`\"release\"`)."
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

  @doc """
  When a Release's tags name a Discogs release that was unlinked, that
  link; otherwise nil.
  """
  def unlinked_tag_id(release_id) do
    with {:ok, id} <- tagged_release_id(release_id),
         %ExternalLink{status: :rejected} = link <-
           Repo.get_by(ExternalLink, subject("release", release_id) ++ [external_id: id]) do
      link
    else
      _ -> nil
    end
  end

  @doc "An Artist's search and its Candidates, or nil when there's none."
  def search_for(artist_id) do
    with %Search{} = search <-
           Repo.one(from s in Search, where: s.artist_id == ^artist_id, preload: :candidates),
         do: mark_rejections(search)
  end

  # Why each Candidate was rejected before, if it was: :unlinked or
  # :none_of_these.
  defp mark_rejections(search) do
    rejections =
      Repo.all(
        from l in ExternalLink,
          where: ^subject("artist", search.artist_id),
          where: l.status == :rejected,
          select: {l.external_id, l.origin}
      )
      |> Map.new(fn {id, origin} ->
        {id, if(origin == :candidate, do: :none_of_these, else: :unlinked)}
      end)

    %{
      search
      | candidates: Enum.map(search.candidates, &%{&1 | rejection: rejections[&1.discogs_id]})
    }
  end

  @doc "A Discogs page for a link."
  def url(%ExternalLink{subject_type: "artist", external_id: id}),
    do: "https://www.discogs.com/artist/#{id}"

  def url(%ExternalLink{subject_type: "release", external_id: id}),
    do: "https://www.discogs.com/release/#{id}"

  def url(%Candidate{discogs_id: id}), do: "https://www.discogs.com/artist/#{id}"

  def url(%Cantella.Editions.Candidate{external_id: id}),
    do: "https://www.discogs.com/release/#{id}"

  @doc """
  Every Artist with Candidates waiting, or being searched for, by name:
  `%{artist, search, releases}`, with the search's Candidates and the
  Artist's Release count.
  """
  def waiting(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok,
       Repo.all(
         from [s, a] in waiting_query(:with_searching),
           select: %{
             artist: a,
             search: s,
             releases:
               subquery(
                 from r in Release, where: r.artist_id == parent_as(:a).id, select: count()
               )
           }
       )
       |> Enum.map(&%{&1 | search: &1.search |> Repo.preload(:candidates) |> mark_rejections()})}
    end
  end

  defp waiting_query(include \\ :waiting) do
    waiting =
      dynamic(
        [s],
        not is_nil(s.searched_at) and is_nil(s.dismissed_at) and
          exists(from c in Candidate, where: c.search_id == parent_as(:s).id)
      )

    filter =
      if include == :with_searching,
        do: dynamic([s], ^waiting or is_nil(s.searched_at)),
        else: waiting

    from s in Search,
      as: :s,
      join: a in assoc(s, :artist),
      as: :a,
      where: ^filter,
      where:
        not exists(
          from l in ExternalLink,
            where:
              l.subject_type == "artist" and l.subject_id == parent_as(:s).artist_id and
                l.status == :linked
        ),
      order_by: a.name
  end

  @doc """
  What needs attention: Artists with Candidates waiting, Releases whose
  edition waits for an Editor, links the tags ask for while another is in
  place, and (for Admins) a failing connection.
  """
  def attention(scope) do
    can_edit = Authorization.can?(scope, :edit_library)

    waiting =
      if can_edit, do: Repo.all(from [s, a] in waiting_query(), select: a), else: []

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
        case Repo.get_by(ExternalLink, subject("artist", artist_id) ++ [external_id: id]) do
          nil ->
            insert_link!("artist", artist_id, id, name, :linked, origin, scope.user.id)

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

      linked_artist(artist_id)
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
        case Repo.get_by(ExternalLink, subject("release", release_id) ++ [external_id: id]) do
          nil ->
            insert_link!("release", release_id, id, name, :linked, origin, scope.user.id)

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
      case request("/releases/#{link.external_id}") do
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
    case Repo.get_by(ExternalLink, subject(type, subject_id) ++ [external_id: id]) do
      nil -> insert_link!(type, subject_id, id, name, :rejected, :candidate, scope.user.id)
      %ExternalLink{status: :linked} = link -> link
      link -> link |> Ecto.Changeset.change(status: :rejected) |> Repo.update!()
    end
  end

  defp connected, do: if(configured?(), do: :ok, else: {:error, "Discogs isn't connected."})

  defp rejected_ids(artist_id),
    do:
      Repo.all(
        from l in ExternalLink,
          where: ^subject("artist", artist_id),
          where: l.status in [:rejected, :not_found],
          select: l.external_id
      )

  defp subject(type, id), do: [subject_type: type, subject_id: id, source: @source]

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
