defmodule Cantella.MusicBrainz.Discographies do
  @moduledoc """
  MusicBrainz Discographies (#66, decision 6): a linked Artist's official
  release groups, fetched weekly, each with the Discogs Master MusicBrainz
  links it to. `Cantella.Discogs.Checklist` merges them with Discogs's
  list, so an Artist not on Discogs still has a checklist.

  Artists also link across sources through MusicBrainz's own Discogs
  links: an Artist linked on one side links on the other when the link
  names exactly one artist, never one that was unlinked.
  """

  import Ecto.Query

  alias Cantella.{Discogs, ExternalLink, MusicBrainz, Repo}
  alias Cantella.Catalogue.Artist
  alias Cantella.MusicBrainz.{Discography, Item}

  @stale_after_days 7

  ## Fetching

  @doc "Queues fetching a linked Artist's Discography."
  def queue(artist_id) do
    name = Repo.one(from a in Artist, where: a.id == ^artist_id, select: a.name)

    MusicBrainz.queue(
      %{"task" => "discography", "artist_id" => artist_id},
      "MusicBrainz · discography of #{name}",
      2
    )
  end

  @doc """
  Queues every linked Artist whose Discography was never fetched, belongs
  to another MusicBrainz artist, or is over a week old; and cross-links
  Artists linked on one side only.
  """
  def queue_due do
    stale = DateTime.add(DateTime.utc_now(), -@stale_after_days, :day)

    Repo.all(
      from l in ExternalLink,
        left_join: d in Discography,
        on: d.artist_id == l.subject_id,
        where: l.subject_type == "artist" and l.source == "musicbrainz" and l.status == :linked,
        where:
          is_nil(d.id) or d.musicbrainz_artist_id != l.external_id or is_nil(d.refreshed_at) or
            d.refreshed_at < ^stale,
        select: l.subject_id
    )
    |> Enum.each(&queue/1)

    for {artist_id, from} <- one_sided(), do: queue_cross_link(artist_id, from)
    :ok
  end

  @doc """
  Queues linking an Artist linked on `from`'s side on the other, when
  both MusicBrainz and the other side are on.
  """
  def queue_cross_link(artist_id, from) do
    other = if from == "discogs", do: "musicbrainz", else: "discogs"

    if MusicBrainz.configured?() and (other != "discogs" or Discogs.configured?()) do
      MusicBrainz.queue(
        %{"task" => "cross_link", "artist_id" => artist_id, "from" => from},
        "MusicBrainz · cross-link an Artist",
        2
      )
    end

    :ok
  end

  # Whether the Artist was ever linked, turned down or looked for on `source`.
  defp looked?(artist_id, source),
    do:
      Repo.exists?(
        from l in ExternalLink,
          where: l.subject_type == "artist" and l.subject_id == ^artist_id and l.source == ^source
      )

  # Artists linked on one side only, and which side: "musicbrainz" when
  # only MusicBrainz knows them and Discogs is on, "discogs" the other way.
  defp one_sided do
    links =
      Repo.all(
        from l in ExternalLink,
          where: l.subject_type == "artist" and l.source in ["discogs", "musicbrainz"],
          select: {l.subject_id, l.source, l.status}
      )
      |> Enum.group_by(&elem(&1, 0), &{elem(&1, 1), elem(&1, 2)})

    for {artist_id, links} <- links,
        linked = for({source, :linked} <- links, do: source),
        sources = Enum.map(links, &elem(&1, 0)),
        [from] <- [linked],
        other = if(from == "discogs", do: "musicbrainz", else: "discogs"),
        # Once looked at, or turned down, it's never asked for again.
        other not in sources,
        other != "discogs" or Discogs.configured?(),
        do: {artist_id, from}
  end

  @doc false
  def refresh(artist_id) do
    with %ExternalLink{external_id: mbid} <- MusicBrainz.linked("artist", artist_id) do
      discography = discography!(artist_id, mbid)

      with {:ok, groups} <- fetch_all(mbid),
           :ok <- Cantella.Discover.Related.fetch_musicbrainz(artist_id, mbid) do
        store(discography, groups)
        discography |> Ecto.Changeset.change(refreshed_at: DateTime.utc_now()) |> Repo.update!()
        Cantella.Discogs.Completionist.queue_needed()
        Cantella.Acquisition.Wanting.queue_apply(artist_id)
        MusicBrainz.broadcast()
        Discogs.broadcast()
      end
    else
      nil -> :ok
    end
  end

  defp discography!(artist_id, mbid) do
    case Repo.get_by(Discography, artist_id: artist_id) do
      %Discography{musicbrainz_artist_id: ^mbid} = discography ->
        discography

      nil ->
        Repo.insert!(%Discography{artist_id: artist_id, musicbrainz_artist_id: mbid})

      discography ->
        Repo.delete_all(from i in Item, where: i.discography_id == ^discography.id)

        discography
        |> Ecto.Changeset.change(musicbrainz_artist_id: mbid, refreshed_at: nil)
        |> Repo.update!()
    end
  end

  # Official release groups only ("website-default"), a hundred at a time.
  defp fetch_all(mbid, offset \\ 0, acc \\ []) do
    case MusicBrainz.get("/release-group",
           artist: mbid,
           "release-group-status": "website-default",
           inc: "url-rels",
           limit: 100,
           offset: offset
         ) do
      {:ok, %{"release-groups" => groups} = body} ->
        acc = acc ++ groups
        total = body["release-group-count"] || 0

        if groups != [] and offset + length(groups) < total,
          do: fetch_all(mbid, offset + length(groups), acc),
          else: {:ok, acc}

      {:ok, _} ->
        {:ok, acc}

      {:error, :not_found} ->
        {:ok, acc}

      error ->
        error
    end
  end

  defp store(discography, groups) do
    now = DateTime.utc_now()

    rows =
      for group <- groups, is_binary(group["id"]) do
        %{
          id: Ecto.UUID.generate(),
          discography_id: discography.id,
          mbid: group["id"],
          title: group["title"] || "Untitled",
          year: year(group["first-release-date"]),
          kind: kind(group["primary-type"], group["secondary-types"] || []),
          discogs_master_id: discogs_master(group["relations"] || []),
          inserted_at: now,
          updated_at: now
        }
      end

    Repo.transaction(fn ->
      for chunk <- Enum.chunk_every(rows, 500) do
        Repo.insert_all(Item, chunk,
          on_conflict: {:replace, [:title, :year, :kind, :discogs_master_id, :updated_at]},
          conflict_target: [:discography_id, :mbid]
        )
      end

      keep = Enum.map(rows, & &1.mbid)

      Repo.delete_all(
        from i in Item, where: i.discography_id == ^discography.id and i.mbid not in ^keep
      )
    end)
  end

  @doc """
  A release group's kind, from its primary and secondary types ("Album",
  ["Live"]): a Live or Compilation secondary type wins.
  """
  def kind(primary, secondary) do
    cond do
      "Compilation" in secondary -> :compilation
      "Live" in secondary -> :live
      primary == "Album" -> :album
      primary == "EP" -> :ep
      primary == "Single" -> :single
      true -> :other
    end
  end

  defp discogs_master(relations) do
    Enum.find_value(relations, fn
      %{"type" => "discogs", "url" => %{"resource" => url}} ->
        case Regex.run(~r{discogs\.com/master/(\d+)}, url) do
          [_, id] -> id
          nil -> nil
        end

      _ ->
        nil
    end)
  end

  defp year(nil), do: nil

  defp year(date) do
    case Integer.parse(date) do
      {n, _} when n > 0 -> n
      _ -> nil
    end
  end

  ## Cross-linking

  @doc false
  # Links an Artist linked on `from`'s side on the other, through
  # MusicBrainz's Discogs link, when it names exactly one artist.
  def cross_link(artist_id, "musicbrainz") do
    with %ExternalLink{external_id: mbid} <- MusicBrainz.linked("artist", artist_id),
         false <- looked?(artist_id, "discogs"),
         {:ok, found} <- MusicBrainz.get("/artist/#{mbid}", inc: "url-rels") do
      ids =
        for %{"type" => "discogs", "url" => %{"resource" => url}} <- found["relations"] || [],
            [_, id] <- [Regex.run(~r{discogs\.com/artist/(\d+)}, url)],
            uniq: true,
            do: id

      case ids do
        [id] -> Discogs.cross_link_artist(artist_id, id)
        _ -> looked!(artist_id, "discogs")
      end
    else
      {:error, :not_found} -> looked!(artist_id, "discogs")
      {:error, _} = error -> error
      _ -> :ok
    end
  end

  def cross_link(artist_id, "discogs") do
    with %ExternalLink{external_id: id} <- Discogs.linked("artist", artist_id),
         false <- looked?(artist_id, "musicbrainz"),
         {:ok, found} <-
           MusicBrainz.get("/url",
             resource: "https://www.discogs.com/artist/#{id}",
             inc: "artist-rels"
           ) do
      artists =
        for %{"artist" => %{"id" => mbid, "name" => name}} <- found["relations"] || [],
            uniq: true,
            do: {mbid, name}

      case artists do
        [{mbid, name}] -> MusicBrainz.cross_link_artist(artist_id, mbid, name)
        _ -> looked!(artist_id, "musicbrainz")
      end
    else
      {:error, :not_found} -> looked!(artist_id, "musicbrainz")
      {:error, _} = error -> error
      _ -> :ok
    end
  end

  # Remembers that the other side was looked for and not found, so it
  # isn't asked again.
  defp looked!(artist_id, source) do
    Repo.insert!(%ExternalLink{
      subject_type: "artist",
      subject_id: artist_id,
      source: source,
      external_id: "none",
      status: :not_found,
      origin: :crossed
    })

    :ok
  end
end
