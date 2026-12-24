defmodule Cantella.MusicBrainz.Editions do
  @moduledoc """
  Finding a Release's edition on MusicBrainz (`Cantella.Editions`
  compares and decides), for a Release whose tags carry no MusicBrainz
  release ID (#66, decision 1).

  A rip log comes first: its MusicBrainz disc ID names the pressing
  (#207, `DiscIds`). When MusicBrainz knows it, those releases are the
  candidates, and only Edition details choose between pressings that
  share it.

  When AcoustID identified its audio, the releases holding all of its
  identified recordings, with the same track count, are the candidates:
  that picks the album, and the Edition details pick the edition.
  Otherwise Cantella searches MusicBrainz by barcode, then catalogue
  number (with the label, or else the Artist), then title and Artist.
  """

  import Ecto.Query

  alias Cantella.{Editions, ExternalLink, MusicBrainz, Repo}
  alias Cantella.AcoustID.Fingerprint
  alias Cantella.MusicBrainz.DiscIds
  alias Cantella.Catalogue.Track
  alias Cantella.Library.AudioFile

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

  @doc false
  # Looks for releases that may fit better than the one linked, and keeps
  # them for an Editor to see. Nothing is linked.
  def review(release_id), do: Editions.review(@source, release_id, &find/2)

  defp link!(release, candidate) do
    link =
      Repo.insert!(%ExternalLink{
        subject_type: "release",
        subject_id: release.id,
        source: @source,
        external_id: candidate.external_id,
        name: candidate.title,
        status: :linked,
        origin: if("disc_id" in candidate.agrees, do: :disc_id, else: :matched),
        details: %{"facts" => candidate.facts}
      })

    MusicBrainz.link_credited_artist(release.artist, candidate.credits)

    # For the Discogs release it names, which a search doesn't say.
    MusicBrainz.queue(
      %{"task" => "release_details", "link_id" => link.id},
      "MusicBrainz · read a release"
    )
  end

  @doc false
  # Looks again for Releases holding audio AcoustID just identified, unless
  # linked, or an Editor said None of these.
  def reconsider(audio_hash) do
    Repo.all(
      from s in Cantella.Editions.Search,
        join: t in Track,
        on: t.release_id == s.release_id,
        join: f in AudioFile,
        on: f.track_id == t.id,
        join: r in assoc(s, :release),
        where: s.source == @source and f.audio_hash == ^audio_hash and is_nil(s.dismissed_at),
        where: s.outcome != :linked or is_nil(s.outcome),
        distinct: true,
        select: {s, r.title}
    )
    |> Enum.each(fn {search, title} ->
      search |> Ecto.Changeset.change(searched_at: nil, outcome: :waiting) |> Repo.update!()
      queue(search.release_id, title)
    end)
  end

  # An Editor's free-text query replaces AcoustID and the automatic path.
  defp find(_release, %{query: query}) when is_binary(query) do
    case MusicBrainz.get("/release", query: query, limit: 25) do
      {:ok, %{"releases" => releases}} ->
        {:ok, Enum.map(releases, &candidate/1)}

      {:ok, _} ->
        {:ok, []}

      {:error, :not_found} ->
        {:ok, []}

      error ->
        error
    end
  end

  # A rip log's disc ID names the pressing, so it comes first, and an
  # exact answer is the whole answer. A near one (same layout, disc ID not
  # added yet) is evidence beside what AcoustID and the searches find.
  defp find(release, ours) do
    case DiscIds.for_release(release.id) do
      {:ok, {:exact, releases}} ->
        {:ok, Enum.map(releases, &Map.put(candidate(&1), :disc_id, :exact))}

      {:ok, {:near, releases}} ->
        with {:ok, others} <- identify(release, ours) do
          near = MapSet.new(releases, & &1["id"])
          seen = MapSet.new(others, & &1.external_id)

          {:ok,
           Enum.map(
             others,
             &if(&1.external_id in near, do: Map.put(&1, :disc_id, :near), else: &1)
           ) ++
             for(r <- releases, r["id"] not in seen, do: Map.put(candidate(r), :disc_id, :near))}
        end

      {:ok, :none} ->
        identify(release, ours)

      error ->
        error
    end
  end

  defp identify(release, ours) do
    case fingerprinted(release, ours) do
      {:ok, []} -> search(release, ours)
      result -> result
    end
  end

  # The releases holding every recording AcoustID identified on the
  # Release, with its track count, looked at in full (at most ten).
  defp fingerprinted(release, ours) do
    listed =
      Repo.all(
        from p in Fingerprint,
          join: f in AudioFile,
          on: f.audio_hash == p.audio_hash,
          join: t in Track,
          on: t.id == f.track_id,
          where: t.release_id == ^release.id and is_nil(f.missing_since),
          where: p.outcome == :identified,
          distinct: true,
          select: {t.id, p.releases}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.map(fn {_track, lists} ->
        for list <- lists,
            r <- list,
            r["track_count"] in [nil, ours.tracks],
            into: MapSet.new(),
            do: r["id"]
      end)

    ids =
      case listed do
        [] -> []
        [first | rest] -> rest |> Enum.reduce(first, &MapSet.intersection/2) |> Enum.sort()
      end

    ids
    |> Enum.take(10)
    |> Enum.reduce_while({:ok, []}, fn id, {:ok, acc} ->
      case MusicBrainz.get("/release/#{id}", inc: "labels+release-groups+media+artist-credits") do
        {:ok, r} -> {:cont, {:ok, acc ++ [Map.put(candidate(r), :recordings, true)]}}
        {:error, :not_found} -> {:cont, {:ok, acc}}
        error -> {:halt, error}
      end
    end)
  end

  # Every release the searches turn up, once, in the order found.
  defp search(release, ours) do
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
      &(Cantella.Catalogue.key(&1["name"]) == Cantella.Catalogue.key(ours.artist) or
          Cantella.Catalogue.key(get_in(&1, ["artist", "name"])) ==
            Cantella.Catalogue.key(ours.artist))
    )
  end

  defp candidate(r) do
    label_info = r["label-info"] || []
    facts = MusicBrainz.facts(r)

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
      tracks:
        r["track-count"] ||
          case r["media"] do
            [_ | _] = media -> media |> Enum.map(&(&1["track-count"] || 0)) |> Enum.sum()
            _ -> nil
          end,
      thumb: nil,
      facts: facts,
      album: Cantella.MusicBrainz.Albums.album_facts(facts),
      tracklist: facts["tracks"] || [],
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
