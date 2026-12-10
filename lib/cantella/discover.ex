defmodule Cantella.Discover do
  @moduledoc """
  Discover (#156): music you don't have, from your own library.

  New is an inbox of albums that newly appeared in the Discography lists
  of artists you hold: anything a refresh found that the lists didn't
  have before. Each stays until the User Wants it, marks it Not
  interested, or marks it Seen; each User's Seen are their own.

  Gaps is every artist you hold missing something from their
  Discography, closest to complete first.

  Related is artists not in the library that the sources relate to
  yours, those more of yours point to first.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Discogs, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Acquisition.Wanting
  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.Discogs.Checklist
  alias Cantella.Discover.{DismissedArtist, RelatedArtist, Seen}

  @topic "discover"

  def subscribe, do: Cantella.Events.subscribe(@topic)

  @doc false
  def broadcast, do: Cantella.Events.broadcast(@topic, {:discover, :changed})

  ## New

  @doc """
  What's new for this User: `[%{artist, entries}]`, newest first, each
  entry a Discography checklist entry that newly appeared and isn't held,
  Wanted, Not interested or Seen.
  """
  def new(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      seen = seen(scope)

      artists = Repo.all(from a in Artist, where: a.id in ^candidates())

      found =
        for {artist, list, wanted} <- with_checklists(scope, artists),
            entries = new_entries(list, seen, wanted),
            entries != [] do
          %{artist: artist, entries: Enum.sort_by(entries, & &1.appeared_at, {:desc, DateTime})}
        end

      {:ok, Enum.sort_by(found, &hd(&1.entries).appeared_at, {:desc, DateTime})}
    end
  end

  @doc "How many albums are new for this User."
  def new_count(%Scope{} = scope) do
    case new(scope) do
      {:ok, found} -> Enum.sum_by(found, &length(&1.entries))
      _ -> 0
    end
  end

  defp new_entries(list, seen, wanted),
    do: for({_kind, entries} <- list.sections, e <- entries, new?(e, seen, wanted), do: e)

  defp new?(entry, seen, wanted) do
    entry.appeared_at != nil and entry.owned == [] and entry.uncatalogued == [] and
      not Checklist.collected?(entry) and
      not entry.not_interested and !Wanting.entry_wanted(wanted, entry) and
      not Enum.any?(entry.keys, &MapSet.member?(seen, &1))
  end

  # Artists you hold a Release by whose listed Release Groups gained
  # something after their first listing: only these can have anything new.
  defp candidates do
    Repo.all(
      from g in Cantella.Catalogue.ReleaseGroup,
        where: g.artist_id in subquery(held()) and g.listed == true,
        where: not is_nil(g.first_seen_at),
        group_by: g.artist_id,
        having: max(g.first_seen_at) > min(g.first_seen_at),
        select: g.artist_id
    )
  end

  ## Gaps

  @doc """
  Every artist you hold missing something from their Discography:
  `[%{artist, score, entries}]`, closest to complete first. Each entry is
  a checklist entry not held, Uncatalogued or Not interested, with
  `wanted` set when it's Wanted already. Works through every artist's
  checklist, so it's slow on a big library; load it asynchronously.
  """
  def gaps(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      found =
        for {artist, list, wanted} <- with_checklists(scope, held_artists()),
            entries = missing(list, wanted),
            entries != [] do
          %{artist: artist, score: list.score, entries: entries}
        end

      {:ok, Enum.sort_by(found, &(-&1.score.owned / max(&1.score.total, 1)))}
    end
  end

  @doc """
  How complete the library is in studio albums, across every Discography
  of an artist you hold: `%{owned, total, artists}`, where `artists` is
  `[%{artist, owned, total}]` for each artist missing some, nearest to
  complete first. Singles, live albums and compilations would swamp it.
  Albums marked Not interested aren't counted unless held.
  """
  def completeness(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      held = held_artists()
      lists = Checklist.checklists(scope, Enum.map(held, & &1.id))

      artists =
        for artist <- held,
            list = lists[artist.id],
            list != nil,
            score = album_score(list),
            score.total > 0 do
          Map.put(score, :artist, artist)
        end

      {:ok,
       %{
         owned: Enum.sum_by(artists, & &1.owned),
         total: Enum.sum_by(artists, & &1.total),
         artists:
           artists
           |> Enum.filter(&(&1.owned > 0 and &1.owned < &1.total))
           |> Enum.sort_by(&(-&1.owned / &1.total))
       }}
    end
  end

  @doc """
  Each artist's studio albums held of those their Discography lists:
  `%{artist_id => %{owned, total}}`, for those with a Discography.
  """
  def album_scores(%Scope{} = scope, artist_ids) do
    for {id, list} <- Checklist.checklists(scope, artist_ids),
        score = album_score(list),
        score.total > 0,
        into: %{},
        do: {id, score}
  end

  @doc "A checklist's studio albums: `%{owned, total}`."
  def album_score(list) do
    counted =
      for {:album, entries} <- list.sections,
          e <- entries,
          not (e.not_interested and e.owned == []),
          do: e

    %{
      owned: Enum.count(counted, &(&1.owned != [] or Checklist.collected?(&1))),
      total: length(counted)
    }
  end

  defp missing(list, wanted) do
    for {_kind, entries} <- list.sections,
        e <- entries,
        e.owned == [] and e.uncatalogued == [] and not e.not_interested,
        # On your shelf already: not a gap.
        not Checklist.collected?(e),
        do: Map.put(e, :wanted, Wanting.entry_wanted(wanted, e) != nil)
  end

  ## Related

  @doc """
  Artists not in the library that sources relate to yours, each once:
  `[%{key, name, discogs_id, mbid, reasons, count}]`, where `reasons` is
  `[%{relation, artist, sources}]` and `count` how many of your artists
  point to it, highest first. `show` narrows to `:relationships` or
  `:similar`. Leaves out artists this User isn't interested in.
  """
  def related(%Scope{} = scope, show \\ :all) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {names, ids} = in_library()
      dismissed = dismissed(scope)

      rows =
        Repo.all(
          from r in RelatedArtist,
            join: a in assoc(r, :artist),
            where: ^shown(show),
            where: r.source in ^sources(),
            preload: [artist: a]
        )

      found =
        rows
        |> Enum.reject(&(MapSet.member?(ids, &1.discogs_id) or MapSet.member?(ids, &1.mbid)))
        |> Enum.group_by(&Discogs.name_key(&1.name))
        |> Enum.reject(fn {key, _} ->
          MapSet.member?(names, key) or MapSet.member?(dismissed, key)
        end)
        |> Enum.map(fn {key, rows} ->
          %{
            key: key,
            name:
              rows
              |> Enum.map(&strip(&1.name))
              |> Enum.frequencies()
              |> Enum.max_by(&elem(&1, 1))
              |> elem(0),
            discogs_id: Enum.find_value(rows, & &1.discogs_id),
            mbid: Enum.find_value(rows, & &1.mbid),
            reasons: reasons(rows),
            count: rows |> Enum.uniq_by(& &1.artist_id) |> length()
          }
        end)

      {:ok, Enum.sort_by(found, &{-&1.count, &1.key})}
    end
  end

  @doc """
  Related, grouped by why: `%{shared: [artist], groups: [%{artist, suggestions}]}`.
  `shared` is artists two or more of yours point to, most first; each
  other artist is under the one artist of yours it comes from, the
  artist with the most suggestions first.
  """
  def related_groups(%Scope{} = scope, show \\ :all) do
    with {:ok, found} <- related(scope, show) do
      {shared, single} = Enum.split_with(found, &(&1.count >= 2))

      groups =
        single
        |> Enum.group_by(&hd(&1.reasons).artist, & &1)
        |> Enum.map(fn {artist, suggestions} -> %{artist: artist, suggestions: suggestions} end)
        |> Enum.sort_by(&{-length(&1.suggestions), &1.artist.name})

      {:ok, %{shared: shared, groups: groups}}
    end
  end

  # A source turned off is left out, as if it had never answered.
  defp sources, do: ["discogs", "musicbrainz"] ++ Cantella.Discover.Similar.on()

  defp shown(:relationships), do: dynamic([r], r.relation != "similar")
  defp shown(:similar), do: dynamic([r], r.relation == "similar")
  defp shown(_all), do: dynamic(true)

  defp reasons(rows) do
    rows
    |> Enum.group_by(&{&1.relation, &1.artist.id})
    |> Enum.map(fn {{relation, _id}, rows} ->
      %{
        relation: relation,
        artist: hd(rows).artist,
        sources: rows |> Enum.map(& &1.source) |> Enum.uniq() |> Enum.sort()
      }
    end)
    |> Enum.sort_by(&{&1.relation == "similar", &1.artist.name})
  end

  # Discogs tells apart artists of the same name with "(2)": not part of it.
  defp strip(name), do: String.replace(name, ~r/\s*\(\d+\)$/, "")

  # The library's artists, by name and by their Discogs and MusicBrainz ids.
  defp in_library do
    names = Repo.all(from a in Artist, select: a.name) |> MapSet.new(&Discogs.name_key/1)

    ids =
      Repo.all(
        from l in Cantella.ExternalLink,
          where: l.subject_type == "artist" and l.status == :linked,
          where: l.source in ["discogs", "musicbrainz"],
          select: l.external_id
      )
      |> MapSet.new()

    {names, ids}
  end

  defp dismissed(%Scope{user: user}) do
    Repo.all(from d in DismissedArtist, where: d.user_id == ^user.id, select: d.name_key)
    |> MapSet.new()
  end

  @doc "Marks an artist Not interested: it leaves Related, from every source."
  def dismiss_artist(%Scope{} = scope, name) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.insert!(
        %DismissedArtist{user_id: scope.user.id, name_key: Discogs.name_key(name), name: name},
        on_conflict: :nothing,
        conflict_target: [:user_id, :name_key]
      )

      broadcast()
    end
  end

  defp held, do: from(r in Release, where: not is_nil(r.artist_id), select: r.artist_id)

  defp held_artists,
    do: Repo.all(from a in Artist, where: a.id in subquery(held()), order_by: a.name)

  # Those of `artists` with a checklist: `{artist, checklist, wanted}`.
  defp with_checklists(scope, artists) do
    ids = Enum.map(artists, & &1.id)
    lists = Checklist.checklists(scope, ids)
    wanted = Wanting.for_artists(ids)

    for artist <- artists, list = lists[artist.id], list != nil do
      {artist, list, Map.get(wanted, artist.id, %{})}
    end
  end

  defp seen(%Scope{user: user}) do
    Repo.all(from s in Seen, where: s.user_id == ^user.id, select: {s.item_type, s.item_id})
    |> MapSet.new()
  end

  @doc "Marks an album Seen, by each of its keys: it leaves New."
  def see(%Scope{} = scope, keys) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      insert_seen(scope, keys)
      broadcast()
    end
  end

  @doc "Marks everything in New Seen."
  def see_all(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, found} <- new(scope) do
      insert_seen(scope, for(%{entries: entries} <- found, e <- entries, key <- e.keys, do: key))
      broadcast()
    end
  end

  defp insert_seen(%Scope{user: user}, keys) do
    now = DateTime.utc_now()

    rows =
      for {type, id} <- Enum.uniq(keys) do
        %{
          id: Ecto.UUID.generate(),
          user_id: user.id,
          item_type: type,
          item_id: id,
          inserted_at: now,
          updated_at: now
        }
      end

    for chunk <- Enum.chunk_every(rows, 1000) do
      Repo.insert_all(Seen, chunk,
        on_conflict: :nothing,
        conflict_target: [:user_id, :item_type, :item_id]
      )
    end

    :ok
  end
end
