defmodule Cantella.Discogs.Editions do
  @moduledoc """
  Finding a Release's edition on Discogs (`Cantella.Editions` compares
  and decides). For a Release whose tags carry no Discogs ID, Cantella
  searches Discogs by barcode, then catalogue number (with the label, or
  else the Artist), then the versions of its Discogs Master when the tags
  give one, then title and Artist.
  """

  import Ecto.Query

  alias Cantella.{Discogs, Editions, ExternalLink, Repo}
  alias Cantella.Catalogue.Release

  @source "discogs"

  @doc """
  Queues looking for the edition of every Release with no Discogs link,
  no Discogs ID in its tags (`tagged`, release ids), and no search yet.
  """
  def queue_unsearched(tagged), do: Editions.queue_unsearched(@source, tagged)

  @doc false
  def queue(release_id, title, asked \\ false) do
    Discogs.queue(
      %{"task" => "match_edition", "release_id" => release_id, "asked" => asked},
      "Discogs · find the edition of #{title}",
      priority(release_id)
    )
  end

  # An album's credit is the surest way to its Artist, so while the Artist
  # has no Discogs link its albums go before the rest, ahead of the slow
  # discography fetches that would otherwise keep them waiting for hours.
  defp priority(release_id) do
    unlinked? =
      Repo.exists?(
        from r in Release,
          as: :r,
          where: r.id == ^release_id,
          where:
            not exists(
              from l in ExternalLink,
                where:
                  l.subject_type == "artist" and l.subject_id == parent_as(:r).artist_id and
                    l.source == ^@source and l.status == :linked
            )
      )

    if unlinked?, do: 1, else: 3
  end

  @doc false
  # When no edition is a sure match but every one that could be it credits
  # the same artist, by the name Discogs gives (numbered, so it names one
  # artist), and that's the Release's Artist, that's the Artist: one look at
  # a release says which Discogs ID.
  def link_agreed_artist(%{artist: nil} = release, candidates),
    do: Discogs.Masters.link_agreed(release, Enum.filter(candidates, &Editions.clear?/1))

  def link_agreed_artist(%{artist: artist} = release, candidates) do
    viable = Enum.filter(candidates, &Editions.clear?/1)
    # No edition is sure, but they may all be of one Master: the album.
    Discogs.Masters.link_agreed(release, viable)

    with nil <- Discogs.linked("artist", artist.id),
         [first | _] <- viable,
         [credited] when is_binary(credited) <- viable |> Enum.map(& &1[:credited]) |> Enum.uniq(),
         true <- Discogs.name_key(credited) == Discogs.name_key(artist.name),
         {:ok, %{"artists" => credits}} <- Discogs.get("/releases/#{first.external_id}"),
         credit when is_map(credit) <- Enum.find(credits, &(&1["name"] == credited)) do
      Discogs.link_credited_artist(artist, [credit])
      Discogs.broadcast()
    end

    :ok
  end

  @doc false
  def perform(release_id, asked),
    do: Editions.perform(@source, release_id, asked, &find/2, &describe_hard/2, &link!/2)

  defp link!(release, candidate) do
    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: @source,
      external_id: candidate.external_id,
      name: candidate.title,
      status: :linked,
      origin: :matched,
      details: %{"master_id" => candidate[:master_id], "facts" => candidate[:facts]}
    })

    Discogs.link_credited_artist(release.artist, candidate[:artists] || [])
  end

  # Every release the searches turn up, once, in the order found.
  # An Editor's free-text query replaces the automatic path.
  defp find(_release, %{query: query} = ours) when is_binary(query) do
    run({:search, [q: query, type: "release", per_page: 25], :any}, ours)
  end

  defp find(release, ours) do
    searches =
      [
        ours.barcode && {:search, [barcode: ours.barcode, type: "release"], :any},
        ours.catalog_number &&
          {:search,
           [catno: ours.catalog_number, type: "release"] ++
             if(ours.label, do: [label: ours.label], else: artist_param(ours)), :artist},
        ours.master && {:versions, ours.master},
        ours.artist &&
          {:search,
           [release_title: release.title, type: "release", per_page: 25] ++ artist_param(ours),
           :artist}
      ]
      |> Enum.filter(& &1)

    Enum.reduce_while(searches, {:ok, []}, fn search, {:ok, acc} ->
      case run(search, ours) do
        {:ok, found} ->
          seen = MapSet.new(acc, & &1.external_id)
          {:cont, {:ok, acc ++ Enum.reject(found, &MapSet.member?(seen, &1.external_id))}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp artist_param(%{various: true}), do: []
  defp artist_param(%{artist: nil}), do: []
  defp artist_param(%{artist: artist}), do: [artist: artist]

  defp run({:search, params, filter}, ours) do
    case Discogs.get("/database/search", params) do
      {:ok, %{"results" => results}} ->
        {:ok,
         for(
           %{"id" => id} = result <- results,
           result["type"] in [nil, "release"],
           filter == :any or by_artist?(result["title"], ours),
           do: from_search(id, result)
         )}

      {:ok, _} ->
        {:ok, []}

      {:error, :not_found} ->
        {:ok, []}

      error ->
        error
    end
  end

  defp run({:versions, master}, _ours) do
    case Discogs.get("/masters/#{master}/versions", per_page: 100) do
      {:ok, %{"versions" => versions}} ->
        {:ok, for(%{"id" => id} = version <- versions, do: from_version(id, version))}

      {:ok, _} ->
        {:ok, []}

      {:error, :not_found} ->
        {:ok, []}

      error ->
        error
    end
  end

  # Discogs titles a search result "Shining (2) - Blackjazz".
  defp by_artist?(title, %{various: true}), do: is_binary(title)

  defp by_artist?(title, ours) do
    case String.split(title || "", " - ", parts: 2) do
      [artist, _title] -> Discogs.name_key(artist) == Discogs.name_key(ours.artist)
      _ -> false
    end
  end

  defp from_search(id, result) do
    %{
      external_id: "#{id}",
      credited: credited(result["title"]),
      title: result["title"] |> String.split(" - ", parts: 2) |> List.last(),
      year: year(result["year"]),
      country: result["country"],
      formats: List.wrap(result["format"]),
      labels: result["label"] |> List.wrap() |> Enum.uniq(),
      catnos: List.wrap(result["catno"]),
      barcodes: List.wrap(result["barcode"]),
      master_id: result["master_id"],
      tracks: nil,
      tracklist: [],
      thumb: Discogs.image(result["thumb"])
    }
  end

  # Discogs titles a search result "Artist - Title".
  defp credited(title) do
    case String.split(title || "", " - ", parts: 2) do
      [artist, _title] -> artist
      _ -> nil
    end
  end

  defp from_version(id, version) do
    %{
      external_id: "#{id}",
      title: version["title"],
      year: year(version["released"]),
      country: version["country"],
      # "format" holds only descriptions ("Album, Promo"); the media are
      # its major formats ("CD").
      formats:
        List.wrap(version["major_formats"]) ++
          ((version["format"] || "") |> String.split(", ") |> Enum.reject(&(&1 == ""))),
      labels: List.wrap(version["label"]),
      catnos: List.wrap(version["catno"]),
      master_id: version["master_id"],
      barcodes: [],
      tracks: nil,
      tracklist: [],
      thumb: Discogs.image(version["thumb"])
    }
  end

  # A release found by barcode or catalogue number is looked at in full,
  # for its track count and every label and identifier.
  defp describe_hard(compared, ours) do
    compared
    |> Enum.reduce_while({:ok, []}, fn candidate, {:ok, acc} ->
      if Editions.hard?(candidate) and Enum.count(acc, &Editions.hard?/1) < 5 do
        case Discogs.get("/releases/#{candidate.external_id}") do
          {:ok, release} ->
            {:cont,
             {:ok, acc ++ [Editions.compare(Map.merge(candidate, from_release(release)), ours)]}}

          {:error, :not_found} ->
            {:cont, {:ok, acc}}

          error ->
            {:halt, error}
        end
      else
        {:cont, {:ok, acc ++ [candidate]}}
      end
    end)
  end

  defp from_release(release) do
    %{
      year: year(release["year"]) || year(release["released"]),
      country: release["country"],
      formats: Enum.flat_map(release["formats"] || [], &[&1["name"] | &1["descriptions"] || []]),
      labels: release["labels"] |> List.wrap() |> Enum.map(& &1["name"]) |> Enum.uniq(),
      catnos: release["labels"] |> List.wrap() |> Enum.map(& &1["catno"]) |> Enum.uniq(),
      barcodes:
        for(%{"type" => "Barcode", "value" => value} <- release["identifiers"] || [], do: value),
      tracks:
        case Enum.filter(release["tracklist"] || [], &(&1["type_"] in [nil, "track"])) do
          [] -> nil
          tracks -> length(tracks)
        end,
      tracklist:
        Discogs.Facts.tracklist(release["tracklist"], Discogs.Facts.credit(release["artists"])),
      master_id: release["master_id"],
      facts: Discogs.facts(release),
      artists: release["artists"] || []
    }
  end

  defp year(nil), do: nil
  defp year(n) when is_integer(n) and n > 0, do: n

  defp year(text) when is_binary(text) do
    case Integer.parse(text) do
      {n, _} when n > 0 -> n
      _ -> nil
    end
  end

  defp year(_), do: nil
end
