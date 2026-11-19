defmodule Cantella.Discogs.Checklist do
  @moduledoc """
  The Discography checklist: a linked Artist's official Discogs items as
  main artist and MusicBrainz release groups, merged, which of them the
  library owns, and the score.

  An item is owned by, in order: an Editor's Match; a linked Release's
  Master (or the release itself when it has no Master); a Release whose
  title matches exactly one item; another edition in the Release's Release
  Group owning one. Anything else is unmatched, never guessed. The score is owned of listed, leaving out what the User marked
  Not interested. Only what the checklist shows changes: files and tags
  are never touched.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Discogs, ExternalLink, MusicBrainz, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.Discogs.{Completionist, Discography, Item, Match, NotInterested}

  @stale_after_days 7

  ## Fetching

  @doc "Queues fetching a linked Artist's Discography."
  def queue(artist_id) do
    name = Repo.one(from a in Artist, where: a.id == ^artist_id, select: a.name)

    Discogs.queue(
      %{"task" => "discography", "artist_id" => artist_id},
      "Discogs · discography of #{name}",
      2
    )
  end

  @doc """
  Queues every linked Artist whose Discography was never fetched, belongs
  to another Discogs artist, or is over a week old.
  """
  def queue_due do
    stale = DateTime.add(DateTime.utc_now(), -@stale_after_days, :day)

    Repo.all(
      from l in ExternalLink,
        left_join: d in Discography,
        on: d.artist_id == l.subject_id,
        where: l.subject_type == "artist" and l.source == "discogs" and l.status == :linked,
        where:
          is_nil(d.id) or d.discogs_artist_id != l.external_id or is_nil(d.refreshed_at) or
            d.refreshed_at < ^stale,
        select: l.subject_id
    )
    |> Enum.each(&queue/1)
  end

  @doc false
  def refresh(artist_id) do
    with %ExternalLink{external_id: discogs_id} <- Discogs.linked("artist", artist_id) do
      discography = discography!(artist_id, discogs_id)

      with {:ok, entries} <- fetch_all(discogs_id),
           :ok <- store(discography, entries),
           :ok <- classify(discography),
           :ok <- learn_masters(artist_id),
           :ok <- Cantella.Discover.Related.fetch_discogs(artist_id, discogs_id) do
        discography |> Ecto.Changeset.change(refreshed_at: DateTime.utc_now()) |> Repo.update!()
        Cantella.Discogs.Completionist.queue_needed()
        Cantella.Acquisition.Wanting.queue_apply(artist_id)
        Discogs.broadcast()
      end
    else
      nil -> :ok
    end
  end

  # Starting over when the Artist is now linked to another Discogs artist.
  defp discography!(artist_id, discogs_id) do
    case Repo.get_by(Discography, artist_id: artist_id) do
      %Discography{discogs_artist_id: ^discogs_id} = discography ->
        discography

      nil ->
        Repo.insert!(%Discography{artist_id: artist_id, discogs_artist_id: discogs_id})

      discography ->
        Repo.delete_all(from i in Item, where: i.discography_id == ^discography.id)

        discography
        |> Ecto.Changeset.change(discogs_artist_id: discogs_id, refreshed_at: nil)
        |> Repo.update!()
    end
  end

  defp fetch_all(discogs_id, page \\ 1, acc \\ []) do
    case Discogs.get("/artists/#{discogs_id}/releases", per_page: 100, page: page, sort: "year") do
      {:ok, %{"releases" => releases} = body} ->
        acc = acc ++ Enum.filter(releases, &(&1["role"] == "Main"))

        if page < (get_in(body, ["pagination", "pages"]) || 1),
          do: fetch_all(discogs_id, page + 1, acc),
          else: {:ok, acc}

      {:ok, _other} ->
        {:ok, acc}

      error ->
        error
    end
  end

  # Releases without a Master carry their formats in the list, so they're
  # sorted straight away; Masters wait for their main release.
  defp store(discography, entries) do
    now = DateTime.utc_now()

    rows =
      for entry <- entries, entry["type"] in ["master", "release"] do
        base = %{
          id: Ecto.UUID.generate(),
          discography_id: discography.id,
          item_type: entry["type"],
          discogs_id: "#{entry["id"]}",
          title: entry["title"] || "Untitled",
          year: if(entry["year"] in [nil, 0], do: nil, else: entry["year"]),
          thumb: Discogs.image(entry["thumb"]),
          main_release_id: entry["main_release"] && "#{entry["main_release"]}",
          kind: nil,
          official: nil,
          classified_at: nil,
          inserted_at: now,
          updated_at: now
        }

        if entry["type"] == "release" and is_binary(entry["format"]) do
          {kind, official} = kind(String.split(entry["format"], ", "), base.title)
          %{base | kind: kind, official: official, classified_at: now}
        else
          base
        end
      end

    {releases, masters} = Enum.split_with(rows, &(&1.item_type == "release"))
    listed = [:title, :year, :thumb, :main_release_id, :updated_at]

    Repo.transaction(fn ->
      for {rows, replace} <- [
            {masters, listed},
            {releases, listed ++ [:kind, :official, :classified_at]}
          ],
          chunk <- Enum.chunk_every(rows, 500) do
        Repo.insert_all(Item, chunk,
          on_conflict: {:replace, replace},
          conflict_target: [:discography_id, :item_type, :discogs_id]
        )
      end

      keep = MapSet.new(rows, &{&1.item_type, &1.discogs_id})

      gone =
        Repo.all(from i in Item, where: i.discography_id == ^discography.id)
        |> Enum.reject(&MapSet.member?(keep, {&1.item_type, &1.discogs_id}))
        |> Enum.map(& &1.id)

      Repo.delete_all(from i in Item, where: i.id in ^gone)
    end)

    Discogs.broadcast()
  end

  # One request per Master, once: its main release's formats.
  defp classify(discography) do
    Repo.all(
      from i in Item,
        where: i.discography_id == ^discography.id and is_nil(i.classified_at),
        order_by: [i.year, i.title]
    )
    |> Enum.with_index(1)
    |> Enum.reduce_while(:ok, fn {item, n}, :ok ->
      result =
        if item.main_release_id,
          do: Discogs.get("/releases/#{item.main_release_id}"),
          else: {:error, :not_found}

      case result do
        {:ok, release} ->
          descriptions =
            Enum.flat_map(release["formats"] || [], &[&1["name"] | &1["descriptions"] || []])

          {kind, official} = kind(descriptions, item.title)
          classified!(item, kind, official)
          if rem(n, 10) == 0, do: Discogs.broadcast()
          {:cont, :ok}

        {:error, :not_found} ->
          classified!(item, :other, nil)
          {:cont, :ok}

        error ->
          Discogs.broadcast()
          {:halt, error}
      end
    end)
  end

  defp classified!(item, kind, official) do
    item
    |> Ecto.Changeset.change(kind: kind, official: official, classified_at: DateTime.utc_now())
    |> Repo.update!()
  end

  @doc """
  An item's kind and whether it's official, from its format names and
  descriptions ("CD", "Album"; "File", "Single"). Discogs has no "live"
  format, so a live album is told by "Live" in its title.
  """
  def kind(descriptions, title) do
    has = &(&1 in descriptions)
    live = Regex.match?(~r/\blive\b/i, title || "")

    kind =
      cond do
        has.("Compilation") -> :compilation
        live and not has.("Single") -> :live
        has.("Album") or has.("Mini-Album") or has.("LP") -> :album
        has.("EP") -> :ep
        has.("Single") or has.("Maxi-Single") -> :single
        true -> :other
      end

    {kind, not has.("Unofficial Release")}
  end

  # A linked Release's Master: Discogs links made before the checklist
  # existed don't know it yet.
  defp learn_masters(artist_id) do
    Repo.all(
      from l in ExternalLink,
        join: r in Release,
        on: r.id == l.subject_id,
        where: l.subject_type == "release" and l.source == "discogs" and l.status == :linked,
        where: r.artist_id == ^artist_id,
        where: not fragment("? \\? 'master_id'", l.details)
    )
    |> Enum.reduce_while(:ok, fn link, :ok ->
      case Discogs.get("/releases/#{link.external_id}") do
        {:ok, release} ->
          link
          |> Ecto.Changeset.change(
            details: Map.put(link.details, "master_id", release["master_id"])
          )
          |> Repo.update!()

          {:cont, :ok}

        {:error, :not_found} ->
          {:cont, :ok}

        error ->
          {:halt, error}
      end
    end)
  end

  ## Reading

  @doc """
  An Artist's checklist for this User, merging its Discogs and MusicBrainz
  lists (#66, decision 6), or nil when neither is linked and fetched:

    * `sections` - `[{kind, entries}]` in `Item.kinds/0` order, then
      `nil` for items not sorted yet; each entry is `%{item, owned,
      uncatalogued, not_interested, sources, only}`, `uncatalogued` being
      the Uncatalogued Releases of it (shown, not counted), `owned` the Releases that
      own it, `sources` the lists holding it, `only` the one source
      holding it when both lists are there, and `appeared_at` when it
      newly appeared in the lists, or nil when it was there from the start
    * `unmatched` - the Artist's Releases matching no item
    * `score` - `%{owned, total}`

  A MusicBrainz release group linked to a Discogs Master is one entry; a
  release group on MusicBrainz alone is an item of type "release-group".
  """
  def checklist(%Scope{} = scope, artist_id, releases \\ nil) do
    discogs = discogs_list(artist_id)
    musicbrainz = musicbrainz_list(artist_id)

    if discogs || musicbrainz do
      releases = releases || Repo.all(from r in Release, where: r.artist_id == ^artist_id)
      build(scope, artist_id, releases, discogs, musicbrainz)
    end
  end

  defp discogs_list(artist_id) do
    with %ExternalLink{external_id: discogs_id} <- Discogs.linked("artist", artist_id),
         %Discography{discogs_artist_id: ^discogs_id} = discography <-
           Repo.get_by(Discography, artist_id: artist_id) do
      {discography,
       Repo.all(
         from i in Item,
           where: i.discography_id == ^discography.id,
           where: is_nil(i.official) or i.official,
           order_by: [asc_nulls_last: i.year, asc: i.title]
       )}
    else
      _ -> nil
    end
  end

  defp musicbrainz_list(artist_id) do
    with %ExternalLink{external_id: mbid} <- MusicBrainz.linked("artist", artist_id),
         %MusicBrainz.Discography{musicbrainz_artist_id: ^mbid, refreshed_at: %DateTime{}} =
           discography <- Repo.get_by(MusicBrainz.Discography, artist_id: artist_id) do
      {discography,
       Repo.all(from i in MusicBrainz.Item, where: i.discography_id == ^discography.id)}
    else
      _ -> nil
    end
  end

  # One entry per album: Discogs items, each with the MusicBrainz release
  # groups linked to it, then release groups on MusicBrainz alone. A
  # release group MusicBrainz links to no Master joins the one Master of
  # the same title and year, when each side has exactly one.
  defp merge(discogs, musicbrainz) do
    items = if discogs, do: elem(discogs, 1), else: []
    groups = if musicbrainz, do: elem(musicbrainz, 1), else: []
    masters = for i <- items, i.item_type == "master", into: MapSet.new(), do: i.discogs_id
    linked = for g <- groups, g.discogs_master_id, into: MapSet.new(), do: g.discogs_master_id
    same = &{Discogs.name_key(&1.title), &1.year}
    first = %{discogs: first_seen(items), musicbrainz: first_seen(groups)}

    unlinked_masters =
      items
      |> Enum.filter(&(&1.item_type == "master" and not MapSet.member?(linked, &1.discogs_id)))
      |> Enum.group_by(same)

    groups =
      groups
      |> Enum.group_by(&(&1.discogs_master_id || same.(&1)))
      |> Enum.flat_map(fn
        {{_title, _year} = key, [group]} ->
          case unlinked_masters[key] do
            [master] -> [%{group | discogs_master_id: master.discogs_id}]
            _ -> [group]
          end

        {_key, groups} ->
          groups
      end)

    joined = Enum.group_by(groups, & &1.discogs_master_id)

    from_discogs =
      for item <- items do
        linked = if item.item_type == "master", do: Map.get(joined, item.discogs_id, []), else: []

        %{
          item: %{item | kind: item.kind || Enum.find_value(linked, & &1.kind)},
          keys: [key(item) | Enum.map(linked, &{"release-group", &1.mbid})],
          titles: [item.title | Enum.map(linked, & &1.title)],
          sources: if(linked == [], do: ["discogs"], else: ["discogs", "musicbrainz"]),
          appeared_at:
            appeared([{item, first.discogs} | Enum.map(linked, &{&1, first.musicbrainz})])
        }
      end

    alone =
      for group <- groups, not MapSet.member?(masters, group.discogs_master_id) do
        %{
          item: %Item{
            item_type: "release-group",
            discogs_id: group.mbid,
            title: group.title,
            year: group.year,
            kind: group.kind,
            official: true,
            inserted_at: group.inserted_at
          },
          keys: [{"release-group", group.mbid}],
          titles: [group.title],
          sources: ["musicbrainz"],
          appeared_at: appeared([{group, first.musicbrainz}])
        }
      end

    (from_discogs ++ alone)
    |> Enum.with_index()
    |> Enum.sort_by(fn {e, i} -> {is_nil(e.item.year), e.item.year, e.item.title, i} end)
    |> Enum.map(&elem(&1, 0))
  end

  # When a list was first fetched: every item stored then shares the time.
  defp first_seen([]), do: nil
  defp first_seen(items), do: items |> Enum.map(& &1.inserted_at) |> Enum.min(DateTime)

  # When an album newly appeared (#156): every list's item of it arrived
  # at a refresh after that list's first fetch. An album some list had
  # from the start isn't new, whenever the others gained it.
  defp appeared(items) do
    if Enum.all?(items, fn {item, first} -> DateTime.compare(item.inserted_at, first) == :gt end),
      do: items |> Enum.map(&elem(&1, 0).inserted_at) |> Enum.min(DateTime)
  end

  defp build(scope, artist_id, releases, discogs, musicbrainz) do
    merged = merge(discogs, musicbrainz)
    both = discogs != nil and musicbrainz != nil
    items = Enum.map(merged, & &1.item)
    owners = owners(merged, releases)
    skipped = not_interested(scope)
    settings = Completionist.settings(scope)

    tracked =
      for item <- items,
          item.item_type in ["master", "release-group"],
          Completionist.on?(settings, artist_id, item.discogs_id),
          into: MapSet.new(),
          do: item.discogs_id

    versions = Completionist.versions(MapSet.to_list(tracked))

    mb_versions =
      merged
      |> Enum.filter(&MapSet.member?(tracked, &1.item.discogs_id))
      |> Enum.flat_map(&release_groups/1)
      |> MusicBrainz.Versions.versions()

    shelf = Cantella.Discogs.Collection.by_key(scope)
    by_edition = by_edition(releases, "discogs")
    mb_by_edition = by_edition(releases, "musicbrainz")
    lists = %{discogs: versions, musicbrainz: mb_versions, both: both}

    entries =
      for %{item: item} = m <- merged do
        # An Uncatalogued Release of the album is shown, never counted (#48).
        {uncatalogued, owned} =
          owners |> Map.get(key(item), []) |> Enum.split_with(&(&1.uncatalogued_kind != nil))

        %{
          item: item,
          # Every source's key for the album: its Master's and release groups'.
          keys: m.keys,
          appeared_at: m.appeared_at,
          owned: owned,
          uncatalogued: uncatalogued,
          sources: m.sources,
          only: if(both and length(m.sources) == 1, do: hd(m.sources)),
          not_interested: Enum.any?(m.keys, &MapSet.member?(skipped, &1)),
          completionist:
            item.item_type in ["master", "release-group"] &&
              Completionist.setting(settings, :master, item.discogs_id),
          tracked: MapSet.member?(tracked, item.discogs_id),
          discogs_lists: discogs_lists(shelf, m.keys)
        }
        |> Map.merge(
          editions(
            m,
            MapSet.member?(tracked, item.discogs_id),
            lists,
            by_edition,
            mb_by_edition,
            owned,
            skipped
          )
        )
      end

    counted = Enum.reject(entries, &(&1.not_interested and &1.owned == []))

    sections =
      for kind <- Item.kinds() ++ [nil],
          section = Enum.filter(entries, &(&1.item.kind == kind)),
          section != [],
          do: {kind, section}

    editions =
      case Enum.filter(entries, & &1.edition_score) do
        [] ->
          nil

        scored ->
          %{
            owned: Enum.sum_by(scored, & &1.edition_score.owned),
            total: Enum.sum_by(scored, & &1.edition_score.total)
          }
      end

    %{
      discography: elem(discogs || musicbrainz, 0),
      sources: Enum.filter([discogs && "discogs", musicbrainz && "musicbrainz"], & &1),
      refreshing: refreshing?(artist_id),
      sections: sections,
      unmatched: unmatched(releases, owners),
      completionist: Completionist.setting(settings, :artist, artist_id),
      score: %{
        owned: Enum.count(counted, &(&1.owned != [])),
        # Not in the library, but on your shelf: in your Discogs collection.
        collected: Enum.count(counted, &(&1.owned == [] and collected?(&1))),
        total: length(counted),
        editions: editions
      }
    }
  end

  @doc "The score alone, for each of `artist_ids` that has a checklist."
  def scores(%Scope{} = scope, artist_ids) do
    for id <- artist_ids, list = checklist(scope, id), list != nil, into: %{} do
      {id, list.score}
    end
  end

  defp key(%Item{item_type: type, discogs_id: id}), do: {type, id}

  # A source's release id => the Releases linked to exactly it.
  defp by_edition(releases, source) do
    ids = Enum.map(releases, & &1.id)
    by_id = Map.new(releases, &{&1.id, &1})

    Repo.all(
      from l in ExternalLink,
        where: l.subject_type == "release" and l.source == ^source and l.status == :linked,
        where: l.subject_id in ^ids,
        select: {l.external_id, l.subject_id}
    )
    |> Enum.group_by(&elem(&1, 0), &by_id[elem(&1, 1)])
  end

  defp release_groups(%{keys: keys}), do: for({"release-group", id} <- keys, do: id)

  @doc """
  The MusicBrainz release groups some User tracks in Completionist mode,
  through a Discogs Master or on MusicBrainz alone, for fetching their
  releases.
  """
  def tracked_release_groups do
    users =
      Repo.all(
        from s in Cantella.Discogs.CompletionistSetting,
          where: s.on,
          distinct: true,
          select: s.user_id
      )

    artists = Repo.all(from d in MusicBrainz.Discography, select: d.artist_id)

    for artist_id <- artists,
        musicbrainz = musicbrainz_list(artist_id),
        musicbrainz != nil,
        merged = merge(discogs_list(artist_id), musicbrainz),
        user_id <- users,
        settings = Completionist.settings(%Scope{user: %Cantella.Accounts.User{id: user_id}}),
        entry <- merged,
        entry.item.item_type in ["master", "release-group"],
        Completionist.on?(settings, artist_id, entry.item.discogs_id),
        mbid <- release_groups(entry),
        uniq: true,
        do: mbid
  end

  # A tracked album's editions from both lists, each owned only through an
  # exact link on either side (#66, decision 7). A MusicBrainz release is
  # the Discogs version it links to, or else the one with its catalogue
  # number and country; the rest stand alone. The album's own Releases
  # linked to none of them are "which version?".
  defp editions(entry, true, lists, by_edition, mb_by_edition, owned, skipped) do
    discogs = if entry.item.item_type == "master", do: lists.discogs[entry.item.discogs_id]
    groups = release_groups(entry)
    fetched = Enum.filter(groups, &Map.has_key?(lists.musicbrainz, &1))

    if is_nil(discogs) and fetched == [] do
      %{versions: nil, unsure: [], edition_score: nil}
    else
      rows =
        for version <- discogs || [] do
          %{
            dom: version.discogs_id,
            version: version,
            url: "https://www.discogs.com/release/#{version.discogs_id}",
            sources: ["discogs"],
            mbid: nil,
            owned: Map.get(by_edition, version.discogs_id, []),
            skip: {"release", version.discogs_id}
          }
        end

      rows =
        fetched
        |> Enum.flat_map(&lists.musicbrainz[&1])
        |> Enum.reduce(rows, &join_release(&2, &1, mb_by_edition))

      both = discogs != nil and fetched != []

      rows =
        for row <- rows do
          Map.merge(row, %{
            only: if(both and length(row.sources) == 1, do: hd(row.sources)),
            not_interested:
              MapSet.member?(skipped, row.skip) or
                (row.mbid != nil and MapSet.member?(skipped, {"mb-release", row.mbid}))
          })
        end

      exact = rows |> Enum.flat_map(& &1.owned) |> MapSet.new(& &1.id)
      counted = Enum.reject(rows, &(&1.not_interested and &1.owned == []))

      %{
        versions: rows,
        unsure: Enum.reject(owned, &MapSet.member?(exact, &1.id)),
        edition_score: %{owned: Enum.count(counted, &(&1.owned != [])), total: length(counted)}
      }
    end
  end

  defp editions(_entry, false, _lists, _by_edition, _mb_by_edition, _owned, _skipped),
    do: %{versions: nil, unsure: [], edition_score: nil}

  defp join_release(rows, release, mb_by_edition) do
    owned = Map.get(mb_by_edition, release.mbid, [])
    open = fn row -> row.mbid == nil and "discogs" in row.sources end

    same_place = fn row ->
      plain(row.version.catno) != nil and plain(row.version.catno) == plain(release.catno) and
        Cantella.Countries.comparable(row.version.country) ==
          Cantella.Countries.comparable(release.country)
    end

    index =
      Enum.find_index(rows, &(open.(&1) and &1.version.discogs_id == release.discogs_release_id)) ||
        case Enum.filter(Enum.with_index(rows), fn {row, _} -> open.(row) and same_place.(row) end) do
          [{_row, i}] -> i
          _ -> nil
        end

    if index do
      List.update_at(rows, index, fn row ->
        %{
          row
          | sources: row.sources ++ ["musicbrainz"],
            mbid: release.mbid,
            owned: Enum.uniq_by(row.owned ++ owned, & &1.id)
        }
      end)
    else
      rows ++
        [
          %{
            dom: "mb-#{release.mbid}",
            version: release,
            url: "https://musicbrainz.org/release/#{release.mbid}",
            sources: ["musicbrainz"],
            mbid: release.mbid,
            owned: owned,
            skip: {"mb-release", release.mbid}
          }
        ]
    end
  end

  defp plain(nil), do: nil

  defp plain(text) do
    case text |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}]/u, "") do
      "" -> nil
      plain -> plain
    end
  end

  # An entry's first key => the Releases owning it.
  defp owners(merged, releases) do
    by_key = for m <- merged, k <- m.keys, into: %{}, do: {k, key(m.item)}

    by_title =
      for m <- merged, title <- Enum.uniq_by(m.titles, &Discogs.name_key/1), reduce: %{} do
        acc -> Map.update(acc, Discogs.name_key(title), [key(m.item)], &[key(m.item) | &1])
      end

    ids = Enum.map(releases, & &1.id)

    matches =
      Repo.all(from m in Match, where: m.release_id in ^ids) |> Map.new(&{&1.release_id, &1})

    links =
      Repo.all(
        from l in ExternalLink,
          where: l.subject_type == "release" and l.status == :linked,
          where: l.source in ["discogs", "musicbrainz"] and l.subject_id in ^ids
      )
      |> Enum.group_by(& &1.subject_id)

    owned =
      Enum.map(releases, fn release ->
        owner =
          case matches[release.id] do
            %Match{discogs_id: nil} -> :not_on_discogs
            %Match{item_type: type, discogs_id: id} -> by_key[{type, id}]
            nil -> nil
          end ||
            Enum.find_value(links[release.id] || [], &linked_item(by_key, &1)) ||
            case by_title[Discogs.name_key(release.title)] do
              [only] -> only
              _ -> nil
            end

        {owner, release}
      end)

    # An edition with no owner of its own takes its Release Group's.
    by_group =
      for {owner, release} <- owned,
          owner not in [nil, :not_on_discogs],
          release.release_group_id != nil,
          into: %{},
          do: {release.release_group_id, owner}

    owned
    |> Enum.map(fn
      {nil, release} -> {by_group[release.release_group_id], release}
      other -> other
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp linked_item(by_key, %ExternalLink{source: "musicbrainz"} = link),
    do: by_key[{"release-group", get_in(link.details, ["facts", "release_group_mbid"])}]

  defp linked_item(by_key, link) do
    case link.details["master_id"] do
      master when master not in [nil, 0] -> by_key[{"master", "#{master}"}]
      _ -> nil
    end || by_key[{"release", link.external_id}]
  end

  # The User's own Discogs collection and wantlist items of an album (#26).
  @doc "Whether an entry is in the User's Discogs collection: a CD, record or tape they own."
  def collected?(entry), do: get_in(entry, [:discogs_lists, :collection]) not in [nil, []]

  defp discogs_lists(shelf, keys) do
    items = keys |> Enum.flat_map(&Map.get(shelf, &1, [])) |> Enum.uniq_by(& &1.id)

    %{
      collection: Enum.filter(items, &(&1.list == "collection")),
      wantlist: Enum.filter(items, &(&1.list == "wantlist"))
    }
  end

  # Uncatalogued Releases with no album aren't on a checklist at all.
  defp unmatched(releases, owners) do
    unmatched = MapSet.new(Map.get(owners, nil, []), & &1.id)
    Enum.filter(releases, &(MapSet.member?(unmatched, &1.id) and &1.uncatalogued_kind == nil))
  end

  defp not_interested(%Scope{user: user}) do
    Repo.all(
      from n in NotInterested, where: n.user_id == ^user.id, select: {n.item_type, n.discogs_id}
    )
    |> MapSet.new()
  end

  defp refreshing?(artist_id) do
    Repo.exists?(
      from j in Oban.Job,
        where:
          j.queue in ["discogs", "musicbrainz"] and
            j.state in ["available", "scheduled", "executing", "retryable"],
        where:
          fragment(
            "?->>'task' = 'discography' AND ?->>'artist_id' = ?",
            j.args,
            j.args,
            ^artist_id
          )
    )
  end

  ## Editing

  @doc "Refresh now."
  def refresh_now(%Scope{} = scope, artist_id) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      discogs = Discogs.linked("artist", artist_id)
      musicbrainz = MusicBrainz.linked("artist", artist_id)
      if discogs, do: queue(artist_id)
      if musicbrainz, do: MusicBrainz.Discographies.queue(artist_id)

      if discogs || musicbrainz,
        do: Discogs.broadcast(),
        else: {:error, "This Artist isn't linked to Discogs or MusicBrainz."}
    end
  end

  @doc "Says which item a Release is, or `nil` for Not on Discogs."
  def match(%Scope{} = scope, release_id, item) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {type, id} = if item, do: item, else: {nil, nil}

      Repo.insert!(
        %Match{release_id: release_id, item_type: type, discogs_id: id, user_id: scope.user.id},
        on_conflict: {:replace, [:item_type, :discogs_id, :user_id, :updated_at]},
        conflict_target: :release_id
      )

      Discogs.broadcast()
    end
  end

  @doc "Marks an item Not interested for this User, or not."
  def not_interested(%Scope{} = scope, {type, id}, skip?) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      if skip? do
        Repo.insert!(%NotInterested{user_id: scope.user.id, item_type: type, discogs_id: id},
          on_conflict: :nothing,
          conflict_target: [:user_id, :item_type, :discogs_id]
        )
      else
        Repo.delete_all(
          from n in NotInterested,
            where: n.user_id == ^scope.user.id and n.item_type == ^type and n.discogs_id == ^id
        )
      end

      Discogs.broadcast()
    end
  end
end
