defmodule SongOrbit.Discogs.Editions do
  @moduledoc """
  Edition matching: finding the Discogs release a Release is, from
  whatever its files say (#65, decision 8).

  For a Release whose tags carry no Discogs ID, SongOrbit searches Discogs
  by barcode, then catalogue number (with the label, or else the Artist),
  then the versions of its Discogs Master when the tags give one, then
  title and Artist. Each release found is compared with the Release's
  Edition details, year and track count.

  It links by itself only when exactly one release matches on a barcode
  or catalogue number and nothing else disagrees. Anything less certain
  waits for an Editor with the evidence shown; nothing found stays quiet.
  A release unlinked or turned down is never linked again by itself. No
  files change: the link lives in the database.
  """

  import Ecto.Query

  alias SongOrbit.{Authorization, Discogs, ExternalLink, Repo}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Catalogue.{Release, Track}
  alias SongOrbit.Discogs.{EditionCandidate, EditionSearch}

  @various_artists_mbid "89ad4ac3-39f7-470e-963a-56509c546377"
  @listed 10

  ## Queueing

  @doc """
  Queues looking for the edition of every Release with no Discogs link,
  no Discogs ID in its tags (`tagged`, release ids), and no search yet.
  """
  def queue_unsearched(tagged) do
    unsearched =
      Repo.all(
        from r in Release,
          as: :r,
          where: r.id not in ^tagged,
          where: not exists(from s in EditionSearch, where: s.release_id == parent_as(:r).id),
          where:
            not exists(
              from l in ExternalLink,
                where:
                  l.subject_type == "release" and l.subject_id == parent_as(:r).id and
                    l.source == "discogs" and l.status in [:linked, :conflict]
            ),
          select: r.id
      )

    for id <- unsearched, do: Repo.insert!(%EditionSearch{release_id: id})

    # Including any whose job was lost.
    Repo.all(
      from s in EditionSearch,
        join: r in assoc(s, :release),
        where: is_nil(s.searched_at),
        select: {s.release_id, r.title}
    )
    |> Enum.each(fn {id, title} -> queue(id, title) end)
  end

  defp queue(release_id, title, asked \\ false) do
    Discogs.queue(
      %{"task" => "match_edition", "release_id" => release_id, "asked" => asked},
      "Discogs · find the edition of #{title}",
      3
    )
  end

  ## Matching

  @doc false
  def perform(release_id, asked) do
    with %EditionSearch{} = search <- Repo.get_by(EditionSearch, release_id: release_id),
         %Release{} = release <- Repo.get(Release, release_id) |> Repo.preload(:artist) do
      if Discogs.linked("release", release_id),
        do: searched!(search, :linked, []),
        else: match(search, release, asked)
    else
      nil -> :ok
    end
  end

  defp match(search, release, asked) do
    ours = ours(release)
    rejected = rejected(release.id)

    with {:ok, found} <- find(release, ours) do
      compared =
        found
        |> Enum.reject(&(not asked and &1.discogs_id in rejected))
        |> Enum.map(&compare(&1, ours))

      with {:ok, compared} <- describe_hard(compared, ours) do
        ranked = rank(compared, rejected)

        case Enum.filter(ranked, &hard?/1) do
          [only] ->
            if only.disagrees == [] and only.discogs_id not in rejected,
              do: link!(search, release, only),
              else: wait(search, ranked)

          _ ->
            wait(search, ranked)
        end
      end
    end
  end

  # What the Release says about itself.
  defp ours(release) do
    tracks = Repo.aggregate(from(t in Track, where: t.release_id == ^release.id), :count)

    %{
      title: release.title,
      artist: release.artist && release.artist.name,
      various: release.artist && release.artist.musicbrainz_id == @various_artists_mbid,
      barcode: release.barcode,
      catalog_number: release.catalog_number,
      label: release.label,
      country: release.country,
      media: release.media,
      year: release.year,
      tracks: tracks,
      master: release.discogs_master_id
    }
  end

  # Every release the searches turn up, once, in the order found.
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
          seen = MapSet.new(acc, & &1.discogs_id)
          {:cont, {:ok, acc ++ Enum.reject(found, &MapSet.member?(seen, &1.discogs_id))}}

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
      discogs_id: "#{id}",
      title: result["title"] |> String.split(" - ", parts: 2) |> List.last(),
      year: year(result["year"]),
      country: result["country"],
      formats: List.wrap(result["format"]),
      labels: result["label"] |> List.wrap() |> Enum.uniq(),
      catnos: List.wrap(result["catno"]),
      barcodes: List.wrap(result["barcode"]),
      tracks: nil,
      thumb: Discogs.image(result["thumb"])
    }
  end

  defp from_version(id, version) do
    %{
      discogs_id: "#{id}",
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
      barcodes: [],
      tracks: nil,
      thumb: Discogs.image(version["thumb"])
    }
  end

  # A release found by barcode or catalogue number is looked at in full,
  # for its track count and every label and identifier.
  defp describe_hard(compared, ours) do
    compared
    |> Enum.reduce_while({:ok, []}, fn candidate, {:ok, acc} ->
      if hard?(candidate) and Enum.count(acc, &hard?/1) < 5 do
        case Discogs.get("/releases/#{candidate.discogs_id}") do
          {:ok, release} ->
            {:cont, {:ok, acc ++ [compare(Map.merge(candidate, from_release(release)), ours)]}}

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
      master_id: release["master_id"],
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

  ## Comparing

  @doc false
  # Which of the Release's details a Discogs release agrees and disagrees
  # with. A detail either side lacks does neither.
  def compare(candidate, ours) do
    checks = [
      {"barcode", agree(digits(ours.barcode), Enum.map(candidate.barcodes, &digits/1))},
      {"catalog_number",
       agree(
         plain(ours.catalog_number),
         candidate.catnos |> Enum.reject(&(plain(&1) == "none")) |> Enum.map(&plain/1)
       )},
      {"label",
       agree(
         Discogs.name_key(ours.label) |> blank(),
         Enum.map(candidate.labels, &Discogs.name_key/1)
       )},
      {"country", agree(country(ours.country), [country(candidate.country)])},
      {"year", agree(ours.year, [candidate.year])},
      {"media", agree(media(ours.media), Enum.map(candidate.formats, &media/1))},
      {"tracks", agree(ours.tracks, [candidate.tracks])}
    ]

    Map.merge(candidate, %{
      agrees: for({field, :agree} <- checks, do: field),
      disagrees: for({field, :disagree} <- checks, do: field)
    })
  end

  defp agree(nil, _theirs), do: :unknown

  defp agree(ours, theirs) do
    case Enum.reject(theirs, &(&1 in [nil, ""])) do
      [] -> :unknown
      theirs -> if ours in theirs, do: :agree, else: :disagree
    end
  end

  defp hard?(candidate), do: Enum.any?(candidate.agrees, &(&1 in ["barcode", "catalog_number"]))

  defp digits(nil), do: nil
  defp digits(text), do: text |> String.replace(~r/\D/, "") |> blank()

  defp plain(nil), do: nil

  defp plain(text),
    do: text |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}]/u, "") |> blank()

  defp blank(""), do: nil
  defp blank(text), do: text

  # Discogs formats ("CD", "File", "Vinyl", "CDr") and media tags ("CD",
  # "Digital Media", "WEB", "12\" Vinyl") in a few kinds.
  defp media(nil), do: nil

  defp media(text) do
    text = String.downcase(text)

    cond do
      text =~ ~r/\bsacd\b/ -> "sacd"
      text =~ ~r/\bcd/ -> "cd"
      text =~ ~r/vinyl|\blp\b|\d+"/ -> "vinyl"
      text =~ ~r/file|digital|web|download|stream/ -> "file"
      text =~ ~r/cassette|tape/ -> "cassette"
      true -> nil
    end
  end

  # Picard writes country codes ("NO"), Discogs names them ("Norway").
  @countries %{
    "no" => "norway",
    "se" => "sweden",
    "dk" => "denmark",
    "fi" => "finland",
    "de" => "germany",
    "fr" => "france",
    "nl" => "netherlands",
    "be" => "belgium",
    "it" => "italy",
    "es" => "spain",
    "pt" => "portugal",
    "at" => "austria",
    "ch" => "switzerland",
    "pl" => "poland",
    "cz" => "czech republic",
    "ie" => "ireland",
    "gb" => "uk",
    "uk" => "uk",
    "us" => "us",
    "ca" => "canada",
    "mx" => "mexico",
    "br" => "brazil",
    "ar" => "argentina",
    "au" => "australia",
    "nz" => "new zealand",
    "jp" => "japan",
    "kr" => "south korea",
    "cn" => "china",
    "ru" => "russia",
    "xe" => "europe",
    "xw" => "worldwide",
    "united kingdom" => "uk",
    "united states" => "us",
    "usa" => "us"
  }

  defp country(nil), do: nil

  defp country(text) do
    text = text |> String.trim() |> String.downcase()
    Map.get(@countries, text, text) |> blank()
  end

  # Hard matches first, then the most agreement and least disagreement.
  # Rejected releases are marked and listed last.
  defp rank(compared, rejected) do
    compared
    |> Enum.with_index()
    |> Enum.sort_by(fn {c, i} ->
      {c.discogs_id in rejected, not hard?(c), -length(c.agrees), length(c.disagrees), i}
    end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.take(@listed)
  end

  defp link!(search, release, candidate) do
    Repo.transaction(fn ->
      unless Discogs.linked("release", release.id) do
        Repo.insert!(%ExternalLink{
          subject_type: "release",
          subject_id: release.id,
          source: "discogs",
          external_id: candidate.discogs_id,
          name: candidate.title,
          status: :linked,
          origin: :matched,
          details: %{"master_id" => candidate[:master_id]}
        })
      end

      searched!(search, :linked, [])
    end)

    Discogs.link_credited_artist(release.artist, candidate[:artists] || [])
    Discogs.broadcast()
  end

  defp wait(search, []), do: tap(searched!(search, :none, []), fn _ -> Discogs.broadcast() end)

  defp wait(search, ranked) do
    searched!(search, :waiting, ranked)
    Discogs.broadcast()
  end

  defp searched!(search, outcome, candidates) do
    {:ok, _} =
      Repo.transact(fn ->
        Repo.delete_all(from c in EditionCandidate, where: c.search_id == ^search.id)

        candidates
        |> Enum.with_index()
        |> Enum.each(fn {c, position} ->
          Repo.insert!(%EditionCandidate{
            search_id: search.id,
            discogs_id: c.discogs_id,
            title: c.title,
            year: c.year,
            country: c.country,
            formats: c.formats,
            labels: c.labels,
            catnos: c.catnos,
            barcodes: c.barcodes,
            tracks: c.tracks,
            thumb: c.thumb,
            agrees: c.agrees,
            disagrees: c.disagrees,
            position: position
          })
        end)

        {:ok,
         search
         |> Ecto.Changeset.change(
           searched_at: DateTime.utc_now(:second),
           outcome: outcome,
           dismissed_at: nil
         )
         |> Repo.update!()}
      end)

    :ok
  end

  defp rejected(release_id) do
    Repo.all(
      from l in ExternalLink,
        where: l.subject_type == "release" and l.subject_id == ^release_id,
        where: l.source == "discogs" and l.status in [:rejected, :not_found],
        select: l.external_id
    )
  end

  ## Reading

  @doc "A Release's edition search with its Candidates marked, or nil."
  def search_for(release_id) do
    with %EditionSearch{} = search <-
           Repo.one(
             from s in EditionSearch, where: s.release_id == ^release_id, preload: :candidates
           ),
         do: mark_rejections(search)
  end

  defp mark_rejections(search) do
    rejections =
      Repo.all(
        from l in ExternalLink,
          where: l.subject_type == "release" and l.subject_id == ^search.release_id,
          where: l.source == "discogs" and l.status == :rejected,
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

  @doc "Whether a Release's edition search waits for an Editor."
  def waiting?(%EditionSearch{outcome: :waiting, dismissed_at: nil, searched_at: %DateTime{}}),
    do: true

  def waiting?(_search), do: false

  @doc """
  Every Release whose edition search waits for an Editor, or is running,
  by Artist then title: `%{release, search}`.
  """
  def waiting(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok,
       Repo.all(
         from [s, r] in waiting_query(:with_searching),
           left_join: a in assoc(r, :artist),
           order_by: [a.name, r.title],
           preload: [release: {r, artist: a}]
       )
       |> Enum.map(
         &%{release: &1.release, search: &1 |> Repo.preload(:candidates) |> mark_rejections()}
       )}
    end
  end

  @doc "The Releases waiting for an Editor, for Needs attention."
  def attention do
    Repo.all(from [s, r] in waiting_query(), order_by: r.title, select: r)
  end

  defp waiting_query(include \\ :waiting) do
    waiting =
      dynamic(
        [s],
        s.outcome == :waiting and not is_nil(s.searched_at) and is_nil(s.dismissed_at)
      )

    filter =
      if include == :with_searching,
        do: dynamic([s], ^waiting or (is_nil(s.searched_at) and s.outcome == :waiting)),
        else: waiting

    from s in EditionSearch,
      as: :s,
      join: r in assoc(s, :release),
      as: :r,
      where: ^filter,
      where:
        not exists(
          from l in ExternalLink,
            where:
              l.subject_type == "release" and l.subject_id == parent_as(:s).release_id and
                l.source == "discogs" and l.status == :linked
        )
  end

  ## Editing

  @doc "Links a Release to one of its edition Candidates."
  def choose(%Scope{} = scope, candidate_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %EditionCandidate{} = candidate <-
           Repo.get(EditionCandidate, candidate_id) |> Repo.preload(:search) do
      Discogs.link_release_by_user(
        scope,
        candidate.search.release_id,
        candidate.discogs_id,
        candidate.title,
        :confirmed
      )
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc "None of these: turned down, and never suggested by SongOrbit again."
  def dismiss(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %EditionSearch{} = search <- search_for(release_id) do
      Repo.transaction(fn ->
        for c <- search.candidates,
            do: Discogs.reject_or_insert!("release", release_id, c.discogs_id, c.title, scope)

        search
        |> Ecto.Changeset.change(dismissed_at: DateTime.utc_now(:second))
        |> Repo.update!()
      end)

      Discogs.broadcast()
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc "Searches again, showing releases turned down before too, marked."
  def search_again(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         true <- Discogs.configured?() || {:error, "Discogs isn't connected."},
         %Release{} = release <- Repo.get(Release, release_id) do
      search =
        (Repo.get_by(EditionSearch, release_id: release_id) ||
           %EditionSearch{release_id: release_id})
        |> Ecto.Changeset.change(searched_at: nil, outcome: :waiting, dismissed_at: nil)
        |> Repo.insert_or_update!()

      Repo.delete_all(from c in EditionCandidate, where: c.search_id == ^search.id)
      queue(release_id, release.title, true)
      Discogs.broadcast()
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end
end
