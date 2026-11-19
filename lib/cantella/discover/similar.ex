defmodule Cantella.Discover.Similar do
  @moduledoc """
  Similar artists (#156, #162), from every source switched on: ListenBrainz,
  Last.fm, Deezer, TIDAL and Apple Music. Each is asked during an artist's refresh with what's
  known of it: its MusicBrainz ID, its name, and its pages on streaming
  services as MusicBrainz links them. Similar artists are extra: a source
  that isn't answering keeps last time's, and the refresh goes on.
  """

  alias Cantella.{AppleMusic, Authorization, Deezer, LastFm, ListenBrainz, Settings, Tidal}
  alias Cantella.Accounts.Scope

  # Each source: whether it's on, and how to ask it, or nil when it can't be.
  defp sources do
    [
      {"listenbrainz", ListenBrainz.enabled?(),
       fn a -> a.mbid && ListenBrainz.similar(a.mbid) end},
      {"lastfm", LastFm.configured?(),
       fn a -> LastFm.similar(if a.mbid, do: [mbid: a.mbid], else: [name: a.name]) end},
      {"deezer", Deezer.enabled?(),
       fn a -> Deezer.similar(%{name: a.name, id: a.links[:deezer]}) end},
      {"tidal", Tidal.configured?(),
       fn a -> a.links[:tidal] && Tidal.similar(a.links[:tidal]) end},
      {"apple_music", AppleMusic.configured?(),
       fn a -> AppleMusic.similar(%{name: a.name, id: a.links[:apple_music]}) end}
    ]
  end

  @doc "The country whose catalogue TIDAL and Apple Music are asked in, as a code (\"US\")."
  def country, do: Settings.get("catalogue_country", "US")

  @doc "Sets the catalogue country, from a two-letter code."
  def set_country(%Scope{} = scope, code) do
    code = code |> to_string() |> String.trim() |> String.upcase()

    with :ok <- Authorization.authorize(scope, :manage_settings),
         true <- Regex.match?(~r/^[A-Z]{2}$/, code) || {:error, :invalid} do
      Settings.put("catalogue_country", code)
    end
  end

  @doc "The sources switched on, by name."
  def on, do: for({source, true, _ask} <- sources(), do: source)

  @doc """
  Asks every source switched on about an artist, `%{mbid, name, links}`,
  storing what each answers.
  """
  def fetch(artist_id, artist) do
    for {source, true, ask} <- sources() do
      with {:ok, similar} <- ask.(artist) do
        rows =
          for s <- similar,
              do: %{relation: "similar", name: s.name, discogs_id: nil, mbid: s.mbid}

        Cantella.Discover.Related.store(artist_id, source, rows)
      end
    end

    :ok
  end

  # The streaming services' artist pages MusicBrainz links, and the ID in each.
  @links [
    deezer: ~r|deezer\.com/(?:[a-z]{2}/)?artist/(\d+)|,
    tidal: ~r|tidal\.com/(?:browse/)?artist/(\d+)|,
    apple_music: ~r"(?:music|itunes)\.apple\.com/(?:[a-z]{2}/)?artist/(?:[^/]+/)?(?:id)?(\d+)"
  ]

  @doc "An artist's IDs on streaming services, from MusicBrainz's URL relationships."
  def links(relations) do
    for %{"url" => %{"resource" => url}} <- relations,
        {service, pattern} <- @links,
        [_, id] <- [Regex.run(pattern, url)],
        into: %{},
        do: {service, id}
  end
end
