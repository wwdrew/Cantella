defmodule Cantella.Artwork.Search do
  @moduledoc """
  Covers found by searching, beyond a Release's own links: the Cover Art
  Archive's for MusicBrainz releases of the album, Discogs' for its
  releases, and the stores' (Apple Music, Deezer), by artist and title.

  Each is downloaded, kept in the `Store`, measured, and recorded as a
  `Source` of the Release, so fixing can use it like any edition cover.
  A found cover is one of three tiers:

    * `"edition"`: a MusicBrainz or Discogs release whose barcode or
      catalogue number is the Release's own: its cover is this edition's
    * `"album"`: another release of the album: maybe not your edition
    * `"store"`: Apple Music or Deezer artwork: the album's as sold

  Searching only reads; nothing is written to a Storage Root.
  """

  require Logger

  alias Cantella.{Discogs, MusicBrainz, Repo}
  alias Cantella.Artwork.{Client, Image, Source, Store}
  alias Cantella.Catalogue.Release

  @sources ["search_musicbrainz", "search_discogs", "itunes", "deezer"]
  # Covers downloaded per source, at most.
  @per_source 4

  @doc "The sources searching records covers under."
  def sources, do: @sources

  @doc """
  Searches every source for the Release's cover and records what's found,
  replacing earlier results. Returns how many covers were found. A source
  that's down or unconfigured is skipped.
  """
  def run(release_id) do
    release = Release |> Repo.get!(release_id) |> Repo.preload(:artist)
    artist = release.artist && release.artist.name

    if is_nil(artist) or is_nil(release.title) do
      {:ok, 0}
    else
      found =
        for {source, fun} <- [
              {"search_musicbrainz", &musicbrainz/2},
              {"search_discogs", &discogs/2},
              {"itunes", &itunes/2},
              {"deezer", &deezer/2}
            ] do
          images = fun.(release, artist) |> Enum.take(@per_source) |> download()
          record(release.id, source, images)
          length(images)
        end

      {:ok, Enum.sum(found)}
    end
  end

  ## Sources

  defp musicbrainz(release, artist) do
    if MusicBrainz.configured?() do
      query = ~s(release:"#{escape(release.title)}" AND artist:"#{escape(artist)}")

      case MusicBrainz.get("/release", query: query, limit: 10) do
        {:ok, %{"releases" => releases}} ->
          for %{"id" => mbid} = found <- releases do
            catnos = for info <- found["label-info"] || [], do: info["catalog-number"]

            %{
              url: "https://coverartarchive.org/release/#{mbid}/front",
              tier: tier(release, [found["barcode"]], catnos),
              label: label("MusicBrainz", found["date"], found["country"], catnos)
            }
          end

        _ ->
          []
      end
    else
      []
    end
  end

  defp discogs(release, artist) do
    if Discogs.configured?() do
      params = [release_title: release.title, artist: artist, type: "release", per_page: 10]

      case Discogs.get("/database/search", params) do
        {:ok, %{"results" => results}} ->
          for %{"cover_image" => url} = found <- results,
              is_binary(url),
              not String.contains?(url, "spacer.gif") do
            catnos = List.wrap(found["catno"])

            %{
              url: url,
              tier: tier(release, found["barcode"] || [], catnos),
              label: label("Discogs", found["year"], found["country"], catnos)
            }
          end

        _ ->
          []
      end
    else
      []
    end
  end

  # Apple's artwork URLs name their size; asking for 3000 gives the
  # largest it has.
  defp itunes(release, artist) do
    case Client.json("https://itunes.apple.com/search",
           term: "#{artist} #{release.title}",
           entity: "album",
           limit: 5
         ) do
      {:ok, %{"results" => results}} ->
        for %{"artworkUrl100" => url} = found <- results,
            same_artist?(found["artistName"], artist),
            same?(found["collectionName"], release.title),
            do: %{
              url: String.replace(url, ~r{/\d+x\d+bb\.}, "/3000x3000bb."),
              tier: "store",
              label: label("Apple Music", found["releaseDate"], nil, [])
            }

      _ ->
        []
    end
  end

  defp deezer(release, artist) do
    if Cantella.Deezer.enabled?() do
      q = ~s(artist:"#{artist}" album:"#{release.title}")

      case Cantella.Deezer.Client.get("/search/album", q: q, limit: 5) do
        {:ok, %{"data" => albums}} ->
          for %{"cover_xl" => url} = found <- albums,
              is_binary(url),
              same_artist?(get_in(found, ["artist", "name"]), artist),
              same?(found["title"], release.title),
              do: %{url: url, tier: "store", label: "Deezer"}

        _ ->
          []
      end
    else
      []
    end
  end

  ## Recording

  defp download(found) do
    for %{url: url} = cover <- found,
        {:ok, bytes} <- [Client.download(url)],
        image = Image.measure(bytes),
        image.width != nil do
      sha = Store.put(bytes)
      Cantella.Catalogue.Artwork.store(bytes)

      %{
        "sha256" => sha,
        "width" => image.width,
        "height" => image.height,
        "url" => url,
        "tier" => cover.tier,
        "label" => cover.label
      }
    end
    |> Enum.uniq_by(& &1["sha256"])
  end

  defp record(release_id, source, images) do
    now = DateTime.utc_now(:second)

    Repo.insert!(
      %Source{
        release_id: release_id,
        source: source,
        external_id: "search",
        images: images,
        fetched_at: now
      },
      on_conflict: [set: [images: images, fetched_at: now, updated_at: now]],
      conflict_target: [:release_id, :source]
    )
  end

  ## Matching

  # This edition's when its barcode or catalogue number is the Release's.
  defp tier(release, barcodes, catnos) do
    if matches?(release.barcode, barcodes) or matches?(release.catalog_number, catnos),
      do: "edition",
      else: "album"
  end

  defp matches?(nil, _theirs), do: false

  defp matches?(ours, theirs) do
    key = comparable(ours)
    key != "" and Enum.any?(theirs, &(comparable(&1) == key))
  end

  defp comparable(nil), do: ""

  defp comparable(value),
    do: value |> to_string() |> String.downcase() |> String.replace(~r/[\s._\/-]/u, "")

  # The same album: the same title once a trailing "(Deluxe)", "[Remastered]"
  # and the like are set aside. Not one whose title merely contains it,
  # like "Strung Out On OK Computer".
  defp same?(nil, _title), do: false
  defp same?(theirs, ours), do: title_key(theirs) == title_key(ours)

  # By the same artist: tributes and covers albums are someone else's.
  defp same_artist?(nil, _artist), do: false

  defp same_artist?(theirs, ours),
    do: Cantella.Catalogue.key(theirs) == Cantella.Catalogue.key(ours)

  defp title_key(title) do
    title
    |> String.replace(~r/(\s*[\(\[][^\)\]]*[\)\]])+\s*$/u, "")
    |> Cantella.Catalogue.key()
  end

  defp label(source, date, country, catnos) do
    year = date |> to_string() |> String.slice(0, 4)

    [source, year, country | Enum.take(Enum.reject(catnos, &(&1 in [nil, "", "none"])), 1)]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end

  defp escape(text), do: String.replace(text, ~r/(["\\])/, "\\\\\\1")
end
