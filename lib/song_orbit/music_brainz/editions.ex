defmodule SongOrbit.MusicBrainz.Editions do
  @moduledoc """
  Finding a Release's edition on MusicBrainz (`SongOrbit.Editions`
  compares and decides). For a Release whose tags carry no MusicBrainz
  release ID, SongOrbit searches MusicBrainz by barcode, then catalogue
  number (with the label, or else the Artist), then title and Artist.
  MusicBrainz's search answers hold each release's labels, media and
  track count, so nothing more is asked.
  """

  alias SongOrbit.{Editions, ExternalLink, MusicBrainz, Repo}

  @source "musicbrainz"

  @doc """
  Queues looking for the edition of every Release with no MusicBrainz
  link, no MusicBrainz ID in its tags (`tagged`, release ids), and no
  search yet.
  """
  def queue_unsearched(tagged), do: Editions.queue_unsearched(@source, tagged)

  @doc false
  def queue(release_id, title, asked \\ false) do
    MusicBrainz.queue(
      %{"task" => "match_edition", "release_id" => release_id, "asked" => asked},
      "MusicBrainz · find the edition of #{title}",
      3
    )
  end

  @doc false
  def perform(release_id, asked),
    do:
      Editions.perform(
        @source,
        release_id,
        asked,
        &find/2,
        fn compared, _ours -> {:ok, compared} end,
        &link!/2
      )

  defp link!(release, candidate) do
    link =
      Repo.insert!(%ExternalLink{
        subject_type: "release",
        subject_id: release.id,
        source: @source,
        external_id: candidate.external_id,
        name: candidate.title,
        status: :linked,
        origin: :matched,
        details: %{"facts" => candidate.facts}
      })

    MusicBrainz.link_credited_artist(release.artist, candidate.credits)

    # For the Discogs release it names, which a search doesn't say.
    MusicBrainz.queue(
      %{"task" => "release_details", "link_id" => link.id},
      "MusicBrainz · read a release"
    )
  end

  # Every release the searches turn up, once, in the order found.
  defp find(release, ours) do
    searches =
      [
        ours.barcode && {"barcode:#{phrase(ours.barcode)}", :any},
        ours.catalog_number &&
          {"catno:#{phrase(ours.catalog_number)}" <>
             if(ours.label, do: " AND label:#{phrase(ours.label)}", else: artist_query(ours)),
           :artist},
        ours.artist &&
          {"release:#{phrase(release.title)}" <> artist_query(ours), :artist}
      ]
      |> Enum.filter(& &1)

    Enum.reduce_while(searches, {:ok, []}, fn {query, filter}, {:ok, acc} ->
      case MusicBrainz.get("/release", query: query, limit: 25) do
        {:ok, %{"releases" => releases}} ->
          seen = MapSet.new(acc, & &1.external_id)

          found =
            for r <- releases,
                filter == :any or by_artist?(r, ours),
                not MapSet.member?(seen, r["id"]),
                do: candidate(r)

          {:cont, {:ok, acc ++ found}}

        {:ok, _} ->
          {:cont, {:ok, acc}}

        {:error, :not_found} ->
          {:cont, {:ok, acc}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp artist_query(%{various: true}), do: ""
  defp artist_query(%{artist: nil}), do: ""
  defp artist_query(%{artist: artist}), do: " AND artist:#{phrase(artist)}"

  # A quoted Lucene phrase.
  defp phrase(text), do: ~s("#{String.replace(text, ~r/["\\]/, "\\\\\\0")}")

  defp by_artist?(_release, %{various: true}), do: true

  defp by_artist?(release, ours) do
    Enum.any?(
      release["artist-credit"] || [],
      &(SongOrbit.Catalogue.key(&1["name"]) == SongOrbit.Catalogue.key(ours.artist) or
          SongOrbit.Catalogue.key(get_in(&1, ["artist", "name"])) ==
            SongOrbit.Catalogue.key(ours.artist))
    )
  end

  defp candidate(r) do
    label_info = r["label-info"] || []

    %{
      external_id: r["id"],
      title:
        if(r["disambiguation"] in [nil, ""],
          do: r["title"],
          else: "#{r["title"]} (#{r["disambiguation"]})"
        ),
      year: year(r["date"]),
      country: r["country"],
      formats: (r["media"] || []) |> Enum.map(& &1["format"]) |> Enum.reject(&is_nil/1),
      labels: label_info |> Enum.map(&get_in(&1, ["label", "name"])) |> Enum.reject(&is_nil/1),
      catnos:
        label_info
        |> Enum.map(& &1["catalog-number"])
        |> Enum.reject(&(&1 in [nil, "[none]"])),
      barcodes: if(r["barcode"] in [nil, ""], do: [], else: [r["barcode"]]),
      tracks: r["track-count"],
      thumb: nil,
      facts: MusicBrainz.facts(r),
      credits: r["artist-credit"] || []
    }
  end

  defp year(nil), do: nil

  defp year(date) do
    case Integer.parse(date) do
      {n, _} when n > 0 -> n
      _ -> nil
    end
  end
end
