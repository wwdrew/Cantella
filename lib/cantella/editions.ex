defmodule Cantella.Editions do
  @moduledoc """
  Edition matching, for every source: finding which of a source's
  releases a Release is, from whatever its files say (#65, decision 8;
  #66, decision 1). Each source finds its releases (`Cantella.Discogs.Editions`,
  `Cantella.MusicBrainz.Editions`); this compares them with the Release's
  Edition details, year and track count, and decides.

  A source links by itself only when exactly one release matches on a
  barcode or catalogue number and nothing else disagrees. Anything less
  certain waits for an Editor with the evidence shown; nothing found also
  waits so they can free-text search or paste a link. A release unlinked
  or turned down is never linked again by itself. No files change: the
  link lives in the database.
  """

  import Ecto.Query

  alias Cantella.Catalogue.LocalCatalogNumbers
  alias Cantella.{Authorization, ExternalLink, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Release, Track}
  alias Cantella.Editions.{Candidate, Search}

  @various_artists_mbid "89ad4ac3-39f7-470e-963a-56509c546377"
  @listed 10

  # What each source does for edition matching: `configured?/0`,
  # `broadcast/0`, `linked/2`, `link_release_by_user/5`,
  # `reject_or_insert!/5` and `queue_edition/3`.
  defp module("discogs"), do: Cantella.Discogs
  defp module("musicbrainz"), do: Cantella.MusicBrainz

  @doc "A source's name, as shown."
  def source_name("discogs"), do: "Discogs"
  def source_name("files"), do: "Your files"
  def source_name("musicbrainz"), do: "MusicBrainz"
  def source_name("musicbrainz_album"), do: "MusicBrainz (album)"
  def source_name("discogs_master"), do: "Discogs (master)"
  def source_name("acoustid"), do: "AcoustID"
  def source_name("listenbrainz"), do: "ListenBrainz"
  def source_name("lastfm"), do: "Last.fm"
  def source_name("deezer"), do: "Deezer"
  def source_name("tidal"), do: "TIDAL"
  def source_name("apple_music"), do: "Apple Music"

  defdelegate mapping_preview(release_id, candidate), to: Cantella.Editions.Mapping, as: :preview

  ## Queueing

  @doc """
  Queues looking for the edition in `source` of every Release with no
  link there, not in `skip` (release ids), and no search yet.
  """
  def queue_unsearched(source, skip) do
    unsearched =
      Repo.all(
        from r in Release,
          as: :r,
          where: r.id not in ^skip,
          # A matched box speaks for its albums (ADR-0016).
          where: r.id not in ^Cantella.BoxSets.matched_release_ids(),
          # Uncatalogued Releases are never matched to an edition (#48).
          where: is_nil(r.uncatalogued_kind),
          where:
            not exists(
              from s in Search,
                where: s.release_id == parent_as(:r).id and s.source == ^source
            ),
          where:
            not exists(
              from l in ExternalLink,
                where:
                  l.subject_type == "release" and l.subject_id == parent_as(:r).id and
                    l.source == ^source and l.status in [:linked, :conflict]
            ),
          select: r.id
      )

    for id <- unsearched, do: Repo.insert!(%Search{release_id: id, source: source})

    # Including any whose job was lost.
    Repo.all(
      from s in Search,
        join: r in assoc(s, :release),
        as: :release,
        where: s.source == ^source and is_nil(s.searched_at),
        select: {s.release_id, r.title}
    )
    |> Enum.each(fn {id, title} -> module(source).queue_edition(id, title, false) end)
  end

  ## Matching

  @doc """
  Runs a source's search for a Release: `find` returns `{:ok, candidates}`
  (or an error to retry), each found release as a map of what the source
  says; `describe` may look closer at the hard matches; `link` links the
  one sure match.
  """
  def perform(source, release_id, asked, find, describe, link) do
    with %Search{} = search <- Repo.get_by(Search, release_id: release_id, source: source),
         %Release{} = release <- Repo.get(Release, release_id) |> Repo.preload(:artist) do
      if module(source).linked("release", release_id),
        do: searched!(search, :linked, []),
        else: match(search, release, asked, find, describe, link)
    else
      nil -> :ok
    end
  end

  defp match(search, release, asked, find, describe, link) do
    ours = Map.put(ours(release), :query, blank_query(search.query))
    rejected = rejected(release.id, search.source)

    with {:ok, found} <- find.(release, ours) do
      compared =
        found
        |> Enum.reject(&(not asked and &1.external_id in rejected))
        |> Enum.map(&compare(&1, ours))

      with {:ok, compared} <- describe.(compared, ours) do
        ranked = rank(compared, rejected)

        case sure(ranked) do
          %{} = only ->
            if only.external_id not in rejected do
              Repo.transaction(fn ->
                unless module(search.source).linked("release", release.id),
                  do: link.(release, only)

                searched!(search, :linked, [])
              end)

              module(search.source).broadcast()
            else
              wait(search, ranked)
            end

          nil ->
            # No edition is sure, but they may all name the same artist.
            allowed = Enum.reject(ranked, &(&1.external_id in rejected))
            module(search.source).link_agreed_artist(release, allowed)

            wait(search, ranked)
        end
      end
    end
  end

  @doc """
  Looks for releases in a source that may fit a linked Release better than
  its link, and keeps them as Candidates beside it. Never links anything.
  """
  def review(source, release_id, find) do
    with %Release{} = release <- Repo.get(Release, release_id) |> Repo.preload(:artist),
         %ExternalLink{} = current <- module(source).linked("release", release_id) do
      search =
        Repo.get_by(Search, release_id: release_id, source: source) ||
          Repo.insert!(%Search{release_id: release_id, source: source, outcome: :linked})

      ours = Map.put(ours(release), :query, nil)

      with {:ok, found} <- find.(release, ours) do
        ranked =
          found
          |> Enum.reject(&(&1.external_id == current.external_id))
          |> Enum.map(&compare(&1, ours))
          |> rank(rejected(release_id, source))

        searched!(search, :linked, ranked)

        current
        |> Ecto.Changeset.change(
          details:
            current.details
            |> Map.delete("reviewing")
            |> Map.put("reviewed_at", DateTime.to_iso8601(DateTime.utc_now(:second)))
        )
        |> Repo.update!()

        module(source).broadcast()
        :ok
      end
    else
      nil -> :ok
    end
  end

  @doc "Whether nothing about the found release rules it out, track lengths aside."
  def clear?(candidate), do: blocking_disagrees(candidate) == []

  # The one release to link by itself, if there is one: the only hard
  # match, with nothing disagreeing; or, among releases holding all the
  # Release's fingerprinted recordings, the only one nothing disagrees
  # with (#66, decision 1).
  defp sure(ranked) do
    case Enum.filter(ranked, &("disc_id" in &1.agrees and blocking_disagrees(&1) == [])) do
      [only] -> only
      [] -> sure_otherwise(ranked)
      # Pressings sharing one disc layout: a barcode or catalogue number
      # picks one, else an Editor does.
      several -> only_one(Enum.filter(several, &by_number?/1))
    end
  end

  defp by_number?(candidate),
    do: Enum.any?(candidate.agrees, &(&1 in ["barcode", "catalog_number"]))

  defp only_one([only]), do: only
  defp only_one(_), do: nil

  defp sure_otherwise(ranked) do
    case Enum.filter(ranked, &hard?/1) do
      [only] ->
        if blocking_disagrees(only) == [], do: only

      _ ->
        case Enum.filter(
               ranked,
               &("recordings" in &1.agrees and blocking_disagrees(&1) == [])
             ) do
          [only] -> only
          _ -> nil
        end
    end
  end

  # Track lengths are evidence for the Editor, not a hard veto: Discogs
  # durations are often rough, and short test files disagree with them.
  defp blocking_disagrees(%{disagrees: disagrees}),
    do: Enum.reject(disagrees, &(&1 == "lengths"))

  @tolerance_ms 5_000

  @doc "What a Release says about itself, for comparing."
  def ours(release) do
    tracklist =
      Repo.all(
        from t in Track,
          left_join: f in Cantella.Library.AudioFile,
          on: f.track_id == t.id and is_nil(f.missing_since),
          where: t.release_id == ^release.id,
          order_by: [t.disc_number, t.track_number, t.position_key, f.relative_path],
          distinct: t.id,
          select: %{
            disc: t.disc_number,
            number: t.track_number,
            title: t.title,
            duration_ms: f.duration_ms
          }
      )

    %{
      title: release.title,
      artist: release.artist && release.artist.name,
      various: release.artist && release.artist.musicbrainz_id == @various_artists_mbid,
      barcode: release.barcode,
      catalog_number: release.catalog_number,
      label: release.label,
      country: release.country,
      media: release.media,
      # A rip log is a disc ripped, so no download is its edition.
      ripped: Repo.exists?(from l in Cantella.RipLogs.Log, where: l.release_id == ^release.id),
      year: release.year,
      tracks: length(tracklist),
      tracklist: tracklist,
      master: release.discogs_master_id,
      local: LocalCatalogNumbers.for_release(release.id)
    }
  end

  ## Comparing

  @doc """
  Which of the Release's details a found release agrees and disagrees
  with. A detail either side lacks does neither.
  """
  def compare(candidate, ours) do
    checks = [
      {"barcode", agree(digits(ours.barcode), Enum.map(candidate.barcodes, &digits/1))},
      {"catalog_number", catalog_number_agree(candidate.catnos, ours)},
      {"label",
       agree(
         Cantella.Discogs.name_key(ours.label) |> blank(),
         Enum.map(candidate.labels, &Cantella.Discogs.name_key/1)
       )},
      {"country", agree(country(ours.country), [country(candidate.country)])},
      {"year", agree(ours.year, [candidate.year])},
      {"media", agree(media(ours.media), Enum.map(candidate.formats, &media/1))},
      {"ripped", ripped_agree(ours[:ripped], candidate.formats)},
      {"tracks", agree(ours.tracks, [candidate.tracks])},
      {"tracklist", tracklist_agree(ours[:tracklist] || [], candidate[:tracklist])},
      {"lengths", lengths_agree(ours[:tracklist] || [], candidate[:tracklist])}
    ]

    Map.merge(candidate, %{
      agrees:
        disc_agrees(candidate[:disc_id]) ++
          if(candidate[:recordings], do: ["recordings"], else: []) ++
          for({field, :agree} <- checks, do: field),
      disagrees: for({field, :disagree} <- checks, do: field)
    })
  end

  # Ripped from a disc: a release that is only ever a download, file, record
  # or tape can't be it. Otherwise nothing is said.
  defp ripped_agree(true, formats) do
    kinds = formats |> Enum.map(&media/1) |> Enum.reject(&is_nil/1)

    if kinds != [] and Enum.all?(kinds, &(&1 in ["file", "vinyl", "cassette"])),
      do: :disagree,
      else: :unknown
  end

  defp ripped_agree(_ripped, _formats), do: :unknown

  # A rip log's disc ID that MusicBrainz knows ("disc_id"), or only a
  # nearly matching layout ("disc_layout").
  defp disc_agrees(:exact), do: ["disc_id"]
  defp disc_agrees(:near), do: ["disc_layout"]
  defp disc_agrees(_), do: []

  @weights %{
    "disc_id" => 10,
    "recordings" => 8,
    "disc_layout" => 4,
    "barcode" => 6,
    "catalog_number" => 6,
    "tracklist" => 5,
    "lengths" => 3,
    "label" => 2,
    "tracks" => 2,
    "media" => 1,
    "ripped" => 40,
    "country" => 1,
    "year" => 1
  }

  # A different catalogue number is nearly always a different pressing, so
  # it counts against a match far more than a matching one counts for it.
  @disagree_weights Map.merge(@weights, %{"catalog_number" => 8})

  @doc """
  How well a found release matches, 0 to 100, from the details that agree
  and disagree: a barcode, catalogue number or matching recordings count
  most, a year least, and a disagreement counts half as much again as the
  same agreement. A guide to sort and read the candidates by, not a true
  probability. Nil when nothing could be compared.
  """
  def score(%{agrees: agrees, disagrees: disagrees}) do
    weight = fn fields, weights ->
      Enum.sum(for f <- fields || [], do: Map.get(weights, f, 1))
    end

    {yes, no} = {weight.(agrees, @weights), weight.(disagrees, @disagree_weights) * 1.5}

    if yes + no == 0, do: nil, else: round(100 * yes / (yes + no + 2))
  end

  @doc "A score in words: `:likely` (80 and up), `:possible` (50 and up) or `:unlikely`."
  def match_level(score) when score >= 80, do: :likely
  def match_level(score) when score >= 50, do: :possible
  def match_level(_score), do: :unlikely

  # A number the files mention in their names or comments counts as much as
  # the one in their catalogue number tag.
  defp catalog_number_agree(catnos, ours) do
    if Enum.any?(catnos, &LocalCatalogNumbers.mentions?(Map.get(ours, :local, []), &1)),
      do: :agree,
      else:
        agree(
          plain(ours.catalog_number),
          catnos |> Enum.reject(&(plain(&1) == "none")) |> Enum.map(&plain/1)
        )
  end

  # Titles at the same disc and number: only when the edition lists titled
  # tracks. A missing title on either side is not evidence either way.
  defp tracklist_agree(ours, theirs) when ours == [] or theirs in [nil, []], do: :unknown

  defp tracklist_agree(ours, theirs) do
    titled = Enum.filter(theirs, &is_binary(&1["title"] || &1[:title]))

    cond do
      titled == [] ->
        :unknown

      length(ours) != length(titled) ->
        :disagree

      true ->
        by_place =
          Map.new(titled, fn t ->
            {{t["disc"] || t[:disc] || 1, t["number"] || t[:number]}, t}
          end)

        if Enum.all?(ours, fn our ->
             case by_place[{our.disc || 1, our.number}] do
               nil ->
                 false

               theirs ->
                 title_key(our.title) == title_key(theirs["title"] || theirs[:title])
             end
           end),
           do: :agree,
           else: :disagree
    end
  end

  # Lengths when both sides have them, within five seconds. Soft evidence
  # only (`blocking_disagrees/1`); never vetoes a barcode/catno match.
  defp lengths_agree(ours, theirs) when ours == [] or theirs in [nil, []], do: :unknown

  defp lengths_agree(ours, theirs) do
    by_place =
      Map.new(theirs, fn t ->
        {{t["disc"] || t[:disc] || 1, t["number"] || t[:number]}, t}
      end)

    pairs =
      for our <- ours,
          theirs = by_place[{our.disc || 1, our.number}],
          ours_ms = Map.get(our, :duration_ms),
          theirs_ms = theirs["duration_ms"] || theirs[:duration_ms] || theirs["length_ms"],
          is_integer(ours_ms) and is_integer(theirs_ms),
          do: {ours_ms, theirs_ms}

    cond do
      pairs == [] -> :unknown
      Enum.all?(pairs, fn {a, b} -> abs(a - b) <= @tolerance_ms end) -> :agree
      true -> :disagree
    end
  end

  defp title_key(nil), do: nil

  defp title_key(title),
    do: title |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}]/u, "")

  defp agree(nil, _theirs), do: :unknown

  defp agree(ours, theirs) do
    case Enum.reject(theirs, &(&1 in [nil, ""])) do
      [] -> :unknown
      theirs -> if ours in theirs, do: :agree, else: :disagree
    end
  end

  @doc "Whether two values of a field are the same, as compared here."
  def same?(field, a, b), do: a != nil and normal(field, a) == normal(field, b)

  @doc "A field's value as compared here: equal for values `same?/3` calls the same."
  def comparable(field, value), do: normal(field, value)

  defp normal(:label, value), do: Cantella.Discogs.name_key(value)
  defp normal(:catalog_number, value), do: plain(value)
  defp normal(:barcode, value), do: digits(value)
  defp normal(:country, value), do: country(value)
  defp normal(:media, value), do: media(value) || plain(value)

  defp normal(:genre, list) when is_list(list),
    do:
      list
      |> Enum.map(&(&1 |> to_string() |> String.downcase() |> String.trim()))
      |> Enum.reject(&(&1 == ""))
      |> Enum.sort()

  defp normal(:genre, value) when is_binary(value),
    do: normal(:genre, String.split(value, ";"))

  defp normal(_field, value), do: value |> to_string() |> String.trim()

  @doc """
  Whether a found release matches on a barcode or catalogue number, or
  holds the Release's fingerprinted recordings.
  """
  def hard?(candidate),
    do:
      Enum.any?(
        candidate.agrees,
        &(&1 in ["disc_id", "barcode", "catalog_number", "recordings"])
      )

  defp digits(nil), do: nil
  defp digits(text), do: text |> String.replace(~r/\D/, "") |> blank()

  defp plain(nil), do: nil

  defp plain(text),
    do: text |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}]/u, "") |> blank()

  defp blank(""), do: nil
  defp blank(text), do: text

  # Formats ("CD", "File", "Vinyl", "CDr", "Digital Media") and media tags
  # ("CD", "Digital Media", "WEB", "12\" Vinyl") in a few kinds.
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

  defp country(text), do: Cantella.Countries.comparable(text)

  # Hard matches first, then the most agreement and least disagreement.
  # Rejected releases are marked and listed last.
  defp rank(compared, rejected) do
    compared
    |> Enum.with_index()
    |> Enum.sort_by(fn {c, i} ->
      {c.external_id in rejected, not hard?(c), -length(c.agrees), length(c.disagrees), i}
    end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.take(@listed)
  end

  defp wait(search, ranked) do
    searched!(search, if(ranked == [], do: :none, else: :waiting), ranked)
    module(search.source).broadcast()
  end

  defp searched!(search, outcome, candidates) do
    {:ok, _} =
      Repo.transact(fn ->
        # Two searches of one Release at once take turns, or each keeps
        # its own copy of every Candidate.
        Repo.one!(from s in Search, where: s.id == ^search.id, lock: "FOR UPDATE")
        Repo.delete_all(from c in Candidate, where: c.search_id == ^search.id)

        candidates
        |> Enum.with_index()
        |> Enum.each(fn {c, position} ->
          Repo.insert!(%Candidate{
            search_id: search.id,
            external_id: c.external_id,
            title: c.title,
            year: c.year,
            country: c.country,
            formats: c.formats,
            labels: c.labels,
            catnos: c.catnos,
            barcodes: c.barcodes,
            tracks: c.tracks,
            tracklist: c[:tracklist] || [],
            thumb: c.thumb,
            agrees: c.agrees,
            disagrees: c.disagrees,
            position: position,
            album: c[:album] || %{}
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

  defp rejected(release_id, source) do
    Repo.all(
      from l in ExternalLink,
        where: l.subject_type == "release" and l.subject_id == ^release_id,
        where: l.source == ^source and l.status in [:rejected, :not_found],
        select: l.external_id
    )
  end

  ## Reading

  @doc "A Release's edition search in a source, with its Candidates marked, or nil."
  def search_for(release_id, source) do
    with %Search{} = search <-
           Repo.one(
             from s in Search,
               where: s.release_id == ^release_id and s.source == ^source,
               preload: :candidates
           ),
         do: mark_rejections(search)
  end

  defp mark_rejections(search) do
    rejections =
      Repo.all(
        from l in ExternalLink,
          where: l.subject_type == "release" and l.subject_id == ^search.release_id,
          where: l.source == ^search.source and l.status == :rejected,
          select: {l.external_id, l.origin}
      )
      |> Map.new(fn {id, origin} ->
        {id, if(origin == :candidate, do: :none_of_these, else: :unlinked)}
      end)

    %{
      search
      | candidates: Enum.map(search.candidates, &%{&1 | rejection: rejections[&1.external_id]})
    }
  end

  @doc "Whether a Release's edition search waits for an Editor."
  def waiting?(%Search{outcome: outcome, dismissed_at: nil, searched_at: %DateTime{}})
      when outcome in [:waiting, :none],
      do: true

  def waiting?(_search), do: false

  @doc """
  Every Release whose edition search in a source waits for an Editor, or
  is running, by Artist then title: `%{release, search}`. Includes
  searches that found nothing, so an Editor can free-text or paste.
  """
  def waiting(%Scope{} = scope, source) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok,
       Repo.all(
         from [s, r] in waiting_query(source, :with_searching),
           left_join: a in assoc(r, :artist),
           order_by: [a.name, r.title],
           preload: [release: {r, artist: a}]
       )
       |> Enum.map(
         &%{release: &1.release, search: &1 |> Repo.preload(:candidates) |> mark_rejections()}
       )}
    end
  end

  @doc "The Releases waiting for an Editor in a source, for Needs attention."
  def attention(source) do
    Repo.all(from [s, r] in waiting_query(source), order_by: r.title, select: r)
  end

  defp waiting_query(source, include \\ :waiting) do
    needs_editor =
      dynamic(
        [s],
        s.outcome in [:waiting, :none] and not is_nil(s.searched_at) and is_nil(s.dismissed_at)
      )

    filter =
      if include == :with_searching,
        do:
          dynamic(
            [s],
            ^needs_editor or (is_nil(s.searched_at) and s.outcome == :waiting)
          ),
        else: needs_editor

    from s in Search,
      as: :s,
      join: r in assoc(s, :release),
      as: :r,
      where: s.source == ^source and is_nil(r.uncatalogued_kind),
      where: ^filter,
      where:
        not exists(
          from l in ExternalLink,
            where:
              l.subject_type == "release" and l.subject_id == parent_as(:s).release_id and
                l.source == ^source and l.status == :linked
        ),
      # Once either source knows the album, which pressing it is can wait: it
      # isn't something anyone must be asked.
      where:
        not exists(
          from l in ExternalLink,
            where:
              l.subject_type == "release" and l.subject_id == parent_as(:s).release_id and
                l.source in ["musicbrainz_album", "discogs_master"] and l.status == :linked
        )
  end

  ## Editing

  @doc "Links a Release to one of its edition Candidates."
  def choose(%Scope{} = scope, candidate_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Candidate{} = candidate <- Repo.get(Candidate, candidate_id) |> Repo.preload(:search) do
      module(candidate.search.source).link_release_by_user(
        scope,
        candidate.search.release_id,
        candidate.external_id,
        candidate.title,
        :confirmed
      )
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc "None of these: turned down, and never suggested by Cantella again."
  def dismiss(%Scope{} = scope, release_id, source) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Search{} = search <- search_for(release_id, source) do
      Repo.transaction(fn ->
        for c <- search.candidates,
            do:
              module(source).reject_or_insert!(
                "release",
                release_id,
                c.external_id,
                c.title,
                scope
              )

        search
        |> Ecto.Changeset.change(dismissed_at: DateTime.utc_now(:second))
        |> Repo.update!()
      end)

      module(source).broadcast()
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  Searches again, quietly in the background, every release that is still
  waiting or found nothing and that no Editor turned down, in `sources`.
  Searches made before Cantella could link an album by itself (or take an
  album's track list) get another chance, without anyone pressing a thing.
  Nothing is linked to an edition by this unless it's sure; the rate limits
  pace the requests. Returns how many were queued.
  """
  def look_again_all(sources \\ ["discogs", "musicbrainz"]) do
    for source <- sources,
        {release_id, title} <- waiting_for_another_look(source),
        reduce: 0 do
      count ->
        module(source).queue_edition(release_id, title, false)
        count + 1
    end
  end

  @doc """
  Searches again, in the background, the waiting searches of these
  Releases whose Candidates were turned down on their number of tracks:
  run after their files changed (a disc image split into tracks, say),
  they were compared with the Release as it was. Returns how many.
  """
  def look_again_changed(release_ids) do
    ids = Enum.to_list(release_ids)

    for source <- ["discogs", "musicbrainz"],
        ids != [] and module(source).configured?(),
        {release_id, title} <- waiting_for_another_look(source, ids),
        reduce: 0 do
      count ->
        module(source).queue_edition(release_id, title, false)
        count + 1
    end
  end

  defp waiting_for_another_look(source, only \\ nil) do
    Repo.all(
      from(s in Search,
        as: :search,
        join: r in assoc(s, :release),
        as: :release,
        where: s.source == ^source and is_nil(s.dismissed_at) and s.outcome in [:waiting, :none],
        where:
          not exists(
            from l in ExternalLink,
              where:
                l.subject_type == "release" and l.subject_id == parent_as(:release).id and
                  l.source == ^source and l.status == :linked
          ),
        # An album already known with all it can give needs no new search.
        where:
          not exists(
            from l in ExternalLink,
              where:
                l.subject_type == "release" and l.subject_id == parent_as(:release).id and
                  l.status == :linked and
                  ((^source == "discogs" and l.source == "discogs_master") or
                     (^source == "musicbrainz" and l.source == "musicbrainz_album" and
                        fragment("(? -> 'facts') \\? 'tracks'", l.details)))
          ),
        select: {r.id, r.title}
      )
      |> only_changed(only)
    )
  end

  defp only_changed(query, nil), do: query

  defp only_changed(query, ids) do
    where(
      query,
      [release: r],
      r.id in ^ids and
        exists(
          from c in Candidate,
            where: c.search_id == parent_as(:search).id and "tracks" in c.disagrees
        )
    )
  end

  @doc """
  Searches again, showing releases turned down before too, marked.
  When `query` is given (and non-blank), the source free-text searches
  that instead of the automatic barcode / catalogue / title path.
  """
  def search_again(%Scope{} = scope, release_id, source, query \\ nil) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         true <-
           module(source).configured?() || {:error, "#{source_name(source)} isn't connected."},
         %Release{} = release <- Repo.get(Release, release_id) do
      query = blank_query(query)

      search =
        (Repo.get_by(Search, release_id: release_id, source: source) ||
           %Search{release_id: release_id, source: source})
        |> Ecto.Changeset.change(
          query: query,
          searched_at: nil,
          outcome: :waiting,
          dismissed_at: nil
        )
        |> Repo.insert_or_update!()

      Repo.delete_all(from c in Candidate, where: c.search_id == ^search.id)
      module(source).queue_edition(release_id, release.title, true)
      module(source).broadcast()
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp blank_query(nil), do: nil

  defp blank_query(text) when is_binary(text) do
    case String.trim(text) do
      "" -> nil
      query -> query
    end
  end
end
