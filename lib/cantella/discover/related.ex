defmodule Cantella.Discover.Related do
  @moduledoc """
  Related artists (#156): each library artist's band members, the groups
  they're in, their aliases, subgroups and collaborators, from Discogs and
  MusicBrainz, and similar artists from ListenBrainz and Last.fm. Last.fm
  is asked during the MusicBrainz refresh, by MusicBrainz ID, or during
  the Discogs refresh, by name, for artists not on MusicBrainz. Fetched with each
  artist's Discography refresh, and kept in the database so Discover
  reads them at once.
  """

  import Ecto.Query

  alias Cantella.{Discogs, MusicBrainz, Repo}
  alias Cantella.Catalogue.Artist
  alias Cantella.Discover.RelatedArtist

  # The first fetch for artists whose lists came before related artists did.
  @priority 5

  ## Fetching

  @doc "Fetches an Artist's related artists from Discogs, as part of its refresh."
  def fetch_discogs(artist_id, discogs_id) do
    case Discogs.get("/artists/#{discogs_id}") do
      {:ok, found} ->
        rows =
          for {key, relation} <- [
                {"members", "member"},
                {"groups", "member_of"},
                {"aliases", "alias"}
              ],
              %{"name" => name} = other <- found[key] || [],
              do: %{relation: relation, name: name, discogs_id: id(other["id"]), mbid: nil}

        store(artist_id, "discogs", rows)

        if !MusicBrainz.linked("artist", artist_id),
          do: similar_lastfm(artist_id, name: artist_name(artist_id))

        fetched!(Discogs.Discography, artist_id)

      {:error, :not_found} ->
        store(artist_id, "discogs", [])
        fetched!(Discogs.Discography, artist_id)

      error ->
        error
    end
  end

  # MusicBrainz's relationship types, by direction: what the other artist is to this one.
  @musicbrainz %{
    {"member of band", "backward"} => "member",
    {"member of band", "forward"} => "member_of",
    {"is person", "backward"} => "alias",
    {"is person", "forward"} => "alias",
    {"subgroup", "backward"} => "subgroup",
    {"subgroup", "forward"} => "subgroup",
    {"collaboration", "backward"} => "collaborator",
    {"collaboration", "forward"} => "collaborator"
  }

  @doc "Fetches an Artist's related artists from MusicBrainz, as part of its refresh."
  def fetch_musicbrainz(artist_id, mbid) do
    case MusicBrainz.get("/artist/#{mbid}", inc: "artist-rels") do
      {:ok, found} ->
        rows =
          for %{"type" => type, "artist" => %{"name" => name} = other} = relation <-
                found["relations"] || [],
              kind = @musicbrainz[{type, relation["direction"]}],
              do: %{relation: kind, name: name, discogs_id: nil, mbid: other["id"]}

        store(artist_id, "musicbrainz", rows)
        similar_listenbrainz(artist_id, mbid)
        similar_lastfm(artist_id, mbid: mbid)
        fetched!(MusicBrainz.Discography, artist_id)

      {:error, :not_found} ->
        store(artist_id, "musicbrainz", [])
        fetched!(MusicBrainz.Discography, artist_id)

      error ->
        error
    end
  end

  # Similar artists are extra: when ListenBrainz isn't answering, the
  # ones from last time stay, and the refresh goes on.
  defp similar_listenbrainz(artist_id, mbid) do
    if Cantella.ListenBrainz.enabled?() do
      with {:ok, similar} <- Cantella.ListenBrainz.similar(mbid) do
        rows =
          for s <- similar,
              do: %{relation: "similar", name: s.name, discogs_id: nil, mbid: s.mbid}

        store(artist_id, "listenbrainz", rows)
      end
    end
  end

  defp similar_lastfm(artist_id, artist) do
    if Cantella.LastFm.configured?() do
      with {:ok, similar} <- Cantella.LastFm.similar(artist) do
        rows =
          for s <- similar,
              do: %{relation: "similar", name: s.name, discogs_id: nil, mbid: s.mbid}

        store(artist_id, "lastfm", rows)
      end
    end
  end

  defp artist_name(artist_id),
    do: Repo.one(from a in Artist, where: a.id == ^artist_id, select: a.name)

  defp id(nil), do: nil
  defp id(id), do: "#{id}"

  @doc false
  # Replaces what one source says is related to an Artist.
  def store(artist_id, source, rows) do
    now = DateTime.utc_now()

    rows =
      rows
      |> Enum.uniq_by(&{&1.relation, Discogs.name_key(&1.name)})
      |> Enum.map(
        &Map.merge(&1, %{
          id: Ecto.UUID.generate(),
          artist_id: artist_id,
          source: source,
          inserted_at: now,
          updated_at: now
        })
      )

    Repo.transaction(fn ->
      Repo.delete_all(
        from r in RelatedArtist, where: r.artist_id == ^artist_id and r.source == ^source
      )

      for chunk <- Enum.chunk_every(rows, 500), do: Repo.insert_all(RelatedArtist, chunk)
    end)

    :ok
  end

  defp fetched!(discography, artist_id) do
    Repo.update_all(from(d in discography, where: d.artist_id == ^artist_id),
      set: [related_at: DateTime.utc_now()]
    )

    Cantella.Discover.broadcast()
  end

  ## The first fetch

  @doc """
  Queues fetching related artists for every Artist whose list from
  `source` was fetched before related artists were, behind other work.
  """
  def queue_due(source) do
    {discography, queue, name} =
      case source do
        "discogs" -> {Discogs.Discography, &Discogs.queue/3, "Discogs"}
        "musicbrainz" -> {MusicBrainz.Discography, &MusicBrainz.queue/3, "MusicBrainz"}
      end

    Repo.all(
      from d in discography,
        join: a in Artist,
        on: a.id == d.artist_id,
        where: not is_nil(d.refreshed_at) and is_nil(d.related_at),
        select: {a.id, a.name}
    )
    |> Enum.each(fn {artist_id, artist} ->
      queue.(
        %{"task" => "related", "artist_id" => artist_id},
        "#{name} · artists related to #{artist}",
        @priority
      )
    end)
  end

  @doc "Fetches an Artist's related artists from `source` alone, outside a refresh."
  def fetch(artist_id, "discogs") do
    with %{external_id: id} <- Discogs.linked("artist", artist_id),
         do: fetch_discogs(artist_id, id),
         else: (nil -> :ok)
  end

  def fetch(artist_id, "musicbrainz") do
    with %{external_id: id} <- MusicBrainz.linked("artist", artist_id),
         do: fetch_musicbrainz(artist_id, id),
         else: (nil -> :ok)
  end
end
