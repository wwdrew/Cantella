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
  by `Pacer` at one a second. Changes are broadcast on the
  `"musicbrainz"` topic.
  """

  import Ecto.Query

  alias Cantella.{Authorization, ExternalLink, Repo, Settings}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.MusicBrainz.{Client, Discographies, Editions, Worker}

  @pubsub Cantella.PubSub
  @topic "musicbrainz"
  @source "musicbrainz"
  @various_artists_mbid "89ad4ac3-39f7-470e-963a-56509c546377"
  @release_inc "labels+release-groups+media+artist-credits+url-rels+recordings"

  ## Connection

  @doc "The contact MusicBrainz is told, or nil when MusicBrainz isn't switched on."
  def contact do
    case Application.get_env(:cantella, :musicbrainz_contact) do
      contact when is_binary(contact) and contact != "" -> contact
      _ -> nil
    end
  end

  def configured?, do: contact() != nil

  @doc "At startup: looks for anything new to link. Waits for the next start while migrations are pending."
  def connect do
    if configured?() and migrated?(), do: queue_sweep()
    :ok
  end

  defp migrated? do
    Ecto.Migrator.migrations(Repo) |> Enum.all?(fn {status, _, _} -> status == :up end)
  end

  @doc "The connection as last seen: the last answer, and since when MusicBrainz hasn't answered."
  def status do
    stored = Settings.get("musicbrainz_status", %{})

    %{
      configured: configured?(),
      contact: contact(),
      last_ok_at: datetime(stored["last_ok_at"]),
      failing_since: datetime(stored["failing_since"])
    }
  end

  @doc "MusicBrainz requests waiting to go."
  def queued do
    Repo.aggregate(
      from(j in Oban.Job,
        where: j.queue == "musicbrainz" and j.state in ["available", "scheduled", "retryable"]
      ),
      :count
    )
  end

  @doc "Whether Admins should hear about the connection: failing for over an hour."
  def failing?(status \\ status()) do
    status.configured and status.failing_since != nil and
      DateTime.diff(DateTime.utc_now(), status.failing_since) > 3600
  end

  @doc false
  def get(path, params \\ []) do
    result = Client.get(contact(), path, params)
    record(result)
    result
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
    if before["failing_since"] != changes["failing_since"], do: broadcast()
  end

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

  defp queue_sweep, do: queue(%{"task" => "sweep"}, "MusicBrainz · look for new links")

  @doc false
  def queue(args, label, priority \\ 0) do
    {:ok, _} = args |> Worker.new(meta: %{label: label}, priority: priority) |> Oban.insert()
    :ok
  end

  @doc false
  def queue_edition(release_id, title, asked), do: Editions.queue(release_id, title, asked)

  @doc false
  def perform(%{"task" => "sweep"}), do: sweep()
  def perform(%{"task" => "link_release", "release_id" => id}), do: link_release(id)
  def perform(%{"task" => "release_details", "link_id" => id}), do: release_details(id)

  def perform(%{"task" => "match_edition", "release_id" => id} = args),
    do: Editions.perform(id, args["asked"] == true)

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
        do: from_tags("artist", artist.id, artist.musicbrainz_id, artist.name)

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
    Discographies.queue_due()
    broadcast()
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

  defp link_release(release_id) do
    with %Release{musicbrainz_id: mbid} = release when is_binary(mbid) <-
           Repo.get(Release, release_id) |> Repo.preload(:artist),
         nil <- Repo.get_by(ExternalLink, subject("release", release_id) ++ [external_id: mbid]) do
      case get("/release/#{mbid}", inc: @release_inc) do
        {:ok, found} ->
          from_tags("release", release.id, mbid, found["title"], details(found))
          link_credited_artist(release.artist, found["artist-credit"] || [])
          broadcast()

        {:error, :not_found} ->
          insert_link!("release", release.id, mbid, nil, :not_found, :tags)
          :ok

        error ->
          error
      end
    else
      _ -> :ok
    end
  end

  @doc false
  # What a link keeps of a MusicBrainz release: its facts, and the Discogs
  # release it names.
  def details(release) do
    %{"facts" => facts(release), "discogs_release_id" => discogs_release_id(release)}
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  @doc false
  # What a MusicBrainz release says of a Release, as standard tags hold
  # it: its first label and catalogue number, barcode, media, country,
  # and its IDs. Unknown values are left out.
  def facts(release) do
    label_info = List.first(release["label-info"] || []) || %{}

    credited =
      case release["artist-credit"] do
        [%{"artist" => %{"id" => id}}] -> id
        _ -> nil
      end

    %{
      "label" => get_in(label_info, ["label", "name"]),
      "catalog_number" =>
        if(String.downcase(label_info["catalog-number"] || "[none]") != "[none]",
          do: label_info["catalog-number"]
        ),
      "barcode" => release["barcode"],
      "media" => (release["media"] || []) |> Enum.map(& &1["format"]) |> Enum.find(& &1),
      "country" => release["country"],
      "date" => release["date"],
      "release_mbid" => release["id"],
      "release_group_mbid" => get_in(release, ["release-group", "id"]),
      "album_artist_mbid" => credited,
      "album" => release["title"],
      "album_artist" => credit(release["artist-credit"]),
      "tracks" => tracks(release)
    }
    |> Map.reject(fn {_field, value} -> value in [nil, "", []] end)
  end

  # An artist credit as a tag gives it: each credited name and its join.
  defp credit(nil), do: nil
  defp credit([]), do: nil

  defp credit(credits),
    do:
      Enum.map_join(
        credits,
        &((&1["name"] || get_in(&1, ["artist", "name"])) <> (&1["joinphrase"] || ""))
      )

  # Every track, by disc and number on that disc.
  defp tracks(release) do
    for medium <- release["media"] || [], track <- medium["tracks"] || [] do
      %{
        "disc" => medium["position"] || 1,
        "number" => track["position"],
        "title" => track["title"],
        "artist" => credit(track["artist-credit"]) || credit(release["artist-credit"])
      }
    end
  end

  defp discogs_release_id(release) do
    Enum.find_value(release["relations"] || [], fn
      %{"type" => "discogs", "url" => %{"resource" => url}} ->
        case Regex.run(~r{discogs\.com/release/(\d+)}, url) do
          [_, id] -> id
          nil -> nil
        end

      _ ->
        nil
    end)
  end

  @doc false
  # Links the Release's Artist to the MusicBrainz release's credited
  # artist of the same name, unless that was already looked at.
  def link_credited_artist(nil, _credits), do: :ok
  def link_credited_artist(%Artist{musicbrainz_id: @various_artists_mbid}, _credits), do: :ok

  def link_credited_artist(artist, credits) do
    case Enum.find(
           credits,
           &(Cantella.Catalogue.key(&1["name"] || get_in(&1, ["artist", "name"])) ==
               Cantella.Catalogue.key(artist.name))
         ) do
      %{"artist" => %{"id" => id, "name" => name}} ->
        unless Repo.get_by(ExternalLink, subject("artist", artist.id) ++ [external_id: id]),
          do: from_tags("artist", artist.id, id, name)

        :ok

      _ ->
        :ok
    end
  end

  # Linked, or a conflict when something else already is.
  defp from_tags(type, subject_id, id, name, details \\ %{}) do
    status = if linked(type, subject_id), do: :conflict, else: :linked
    link = insert_link!(type, subject_id, id, name, status, :tags)

    if type == "artist" and status == :linked do
      Discographies.queue(subject_id)
      Discographies.queue_cross_link(subject_id, @source)
    end

    link |> Ecto.Changeset.change(details: details) |> Repo.update!()
  end

  @doc "Links an Artist an Editor added from a MusicBrainz search (#122)."
  def link_added_artist(%Scope{} = scope, artist_id, mbid, name) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      link = insert_link!("artist", artist_id, mbid, name, :linked, :added, scope.user.id)
      Discographies.queue(artist_id)
      Discographies.queue_cross_link(artist_id, @source)
      broadcast()
      {:ok, link}
    end
  end

  @doc false
  # Links an Artist through Discogs's side, unless it's linked or this
  # artist was turned down.
  def cross_link_artist(artist_id, mbid, name) do
    unless linked("artist", artist_id) ||
             Repo.get_by(ExternalLink, subject("artist", artist_id) ++ [external_id: mbid]) do
      insert_link!("artist", artist_id, mbid, name, :linked, :crossed)
      Discographies.queue(artist_id)
      broadcast()
    end

    :ok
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

  defp release_details(link_id) do
    with %ExternalLink{status: :linked, subject_type: "release"} = link <-
           Repo.get(ExternalLink, link_id) do
      case get("/release/#{link.external_id}", inc: @release_inc) do
        {:ok, found} ->
          link
          |> Ecto.Changeset.change(
            name: link.name || found["title"],
            details: Map.merge(link.details, details(found))
          )
          |> Repo.update!()

          release = Repo.get(Release, link.subject_id) |> Repo.preload(:artist)
          if release, do: link_credited_artist(release.artist, found["artist-credit"] || [])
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
      failing: Authorization.can?(scope, :manage_settings) and failing?()
    }
  end

  ## Editing

  @doc """
  Links a Release to a pasted MusicBrainz release link, such as
  `https://musicbrainz.org/release/09607242-9d17-3800-99f9-dd1933b49121`.
  """
  def add_release_link(%Scope{} = scope, release_id, text) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         :ok <- connected(),
         [_, id] <- Regex.run(~r"musicbrainz\.org/release/([0-9a-f-]{36})", text || "") do
      link_release_by_user(scope, release_id, id, nil, :added)
    else
      nil -> {:error, "That isn't a MusicBrainz release link."}
      error -> error
    end
  end

  @doc false
  # An Editor's link of a Release: what MusicBrainz says of it comes after.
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

      queue(%{"task" => "release_details", "link_id" => link.id}, "MusicBrainz · read a release")
      broadcast()
      {:ok, link}
    end
  end

  @doc "Unlinks; the link is remembered as rejected, so nothing makes it again."
  def unlink(%Scope{} = scope, link_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %ExternalLink{status: :linked, source: @source} = link <- Repo.get(ExternalLink, link_id) do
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
         %ExternalLink{status: :conflict, source: @source} = link <-
           Repo.get(ExternalLink, link_id) do
      Repo.transaction(fn ->
        if choice == :use do
          if current = linked(link.subject_type, link.subject_id) do
            current
            |> Ecto.Changeset.change(status: :rejected, user_id: scope.user.id)
            |> Repo.update!()
          end

          link |> Ecto.Changeset.change(status: :linked) |> Repo.update!()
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

  defp connected,
    do: if(configured?(), do: :ok, else: {:error, "MusicBrainz isn't switched on."})

  defp subject(type, id), do: [subject_type: type, subject_id: id, source: @source]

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

  ## Updates

  def subscribe, do: Phoenix.PubSub.subscribe(@pubsub, @topic)

  @doc false
  def broadcast do
    Phoenix.PubSub.broadcast(@pubsub, @topic, {:musicbrainz, :changed})
    # Links may have changed, so may the edition covers to fetch.
    Cantella.Artwork.queue_sources_due()
    :ok
  end
end
