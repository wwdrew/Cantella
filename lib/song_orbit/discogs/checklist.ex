defmodule SongOrbit.Discogs.Checklist do
  @moduledoc """
  The Discography checklist: a linked Artist's official Discogs items as
  main artist, which of them the library owns, and the score.

  An item is owned by, in order: an Editor's Match; a linked Release's
  Master (or the release itself when it has no Master); a Release whose
  title matches exactly one item; another edition in the Release's Release
  Group owning one. Anything else is unmatched, never guessed. The score is owned of listed, leaving out what the User marked
  Not interested. Only what the checklist shows changes: files and tags
  are never touched.
  """

  import Ecto.Query

  alias SongOrbit.{Authorization, Discogs, ExternalLink, Repo}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Catalogue.{Artist, Release}
  alias SongOrbit.Discogs.{Completionist, Discography, Item, Match, NotInterested}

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
           :ok <- learn_masters(artist_id) do
        discography |> Ecto.Changeset.change(refreshed_at: DateTime.utc_now()) |> Repo.update!()
        SongOrbit.Discogs.Completionist.queue_needed()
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
  An Artist's checklist for this User, or nil when the Artist isn't linked
  or nothing's been fetched:

    * `sections` - `[{kind, entries}]` in `Item.kinds/0` order, then
      `nil` for items not sorted yet; each entry is `%{item, owned,
      not_interested}`, `owned` being the Releases that own it
    * `unmatched` - the Artist's Releases matching no item
    * `score` - `%{owned, total}`
  """
  def checklist(%Scope{} = scope, artist_id, releases \\ nil) do
    with %ExternalLink{external_id: discogs_id} <- Discogs.linked("artist", artist_id),
         %Discography{discogs_artist_id: ^discogs_id} = discography <-
           Repo.get_by(Discography, artist_id: artist_id) do
      releases = releases || Repo.all(from r in Release, where: r.artist_id == ^artist_id)

      items =
        Repo.all(
          from i in Item,
            where: i.discography_id == ^discography.id,
            where: is_nil(i.official) or i.official,
            order_by: [asc_nulls_last: i.year, asc: i.title]
        )

      owners = owners(items, releases)
      skipped = not_interested(scope)
      settings = Completionist.settings(scope)

      tracked =
        for item <- items,
            item.item_type == "master",
            Completionist.on?(settings, artist_id, item.discogs_id),
            into: MapSet.new(),
            do: item.discogs_id

      versions = Completionist.versions(MapSet.to_list(tracked))
      by_edition = by_edition(releases)

      entries =
        for item <- items do
          key = key(item)
          owned = Map.get(owners, key, [])

          %{
            item: item,
            owned: owned,
            not_interested: MapSet.member?(skipped, key),
            completionist:
              item.item_type == "master" &&
                Completionist.setting(settings, :master, item.discogs_id),
            tracked: MapSet.member?(tracked, item.discogs_id)
          }
          |> Map.merge(editions(item, tracked, versions, by_edition, owned, skipped))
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
        discography: discography,
        refreshing: refreshing?(artist_id),
        sections: sections,
        unmatched: unmatched(releases, owners),
        completionist: Completionist.setting(settings, :artist, artist_id),
        score: %{
          owned: Enum.count(counted, &(&1.owned != [])),
          total: length(counted),
          editions: editions
        }
      }
    else
      _ -> nil
    end
  end

  @doc "The score alone, for each of `artist_ids` that has a checklist."
  def scores(%Scope{} = scope, artist_ids) do
    for id <- artist_ids, list = checklist(scope, id), list != nil, into: %{} do
      {id, list.score}
    end
  end

  defp key(%Item{item_type: type, discogs_id: id}), do: {type, id}

  # Discogs release id => the Releases linked to exactly it.
  defp by_edition(releases) do
    ids = Enum.map(releases, & &1.id)
    by_id = Map.new(releases, &{&1.id, &1})

    Repo.all(
      from l in ExternalLink,
        where: l.subject_type == "release" and l.source == "discogs" and l.status == :linked,
        where: l.subject_id in ^ids,
        select: {l.external_id, l.subject_id}
    )
    |> Enum.group_by(&elem(&1, 0), &by_id[elem(&1, 1)])
  end

  # A tracked Master's versions, each owned only through an exact link;
  # the album's own Releases linked to none of them are "which version?".
  defp editions(item, tracked, versions, by_edition, owned, skipped) do
    case {MapSet.member?(tracked, item.discogs_id), versions[item.discogs_id]} do
      {true, list} when is_list(list) ->
        rows =
          for version <- list do
            %{
              version: version,
              owned: Map.get(by_edition, version.discogs_id, []),
              not_interested: MapSet.member?(skipped, {"release", version.discogs_id})
            }
          end

        exact = rows |> Enum.flat_map(& &1.owned) |> MapSet.new(& &1.id)
        counted = Enum.reject(rows, &(&1.not_interested and &1.owned == []))

        %{
          versions: rows,
          unsure: Enum.reject(owned, &MapSet.member?(exact, &1.id)),
          edition_score: %{owned: Enum.count(counted, &(&1.owned != [])), total: length(counted)}
        }

      _ ->
        %{versions: nil, unsure: [], edition_score: nil}
    end
  end

  # Item key => the Releases owning it.
  defp owners(items, releases) do
    by_key = Map.new(items, &{key(&1), &1})
    by_title = Enum.group_by(items, &Discogs.name_key(&1.title))
    ids = Enum.map(releases, & &1.id)

    matches =
      Repo.all(from m in Match, where: m.release_id in ^ids) |> Map.new(&{&1.release_id, &1})

    links =
      Repo.all(
        from l in ExternalLink,
          where: l.subject_type == "release" and l.source == "discogs" and l.status == :linked,
          where: l.subject_id in ^ids
      )
      |> Map.new(&{&1.subject_id, &1})

    owned =
      Enum.map(releases, fn release ->
        owner =
          case matches[release.id] do
            %Match{discogs_id: nil} -> :not_on_discogs
            %Match{item_type: type, discogs_id: id} -> found(by_key, {type, id})
            nil -> nil
          end ||
            linked_item(by_key, links[release.id]) ||
            case by_title[Discogs.name_key(release.title)] do
              [item] -> key(item)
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

  defp found(by_key, key), do: if(Map.has_key?(by_key, key), do: key)

  defp linked_item(_by_key, nil), do: nil

  defp linked_item(by_key, link) do
    case link.details["master_id"] do
      master when master not in [nil, 0] -> found(by_key, {"master", "#{master}"})
      _ -> nil
    end || found(by_key, {"release", link.external_id})
  end

  defp unmatched(releases, owners) do
    unmatched = MapSet.new(Map.get(owners, nil, []), & &1.id)
    Enum.filter(releases, &MapSet.member?(unmatched, &1.id))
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
          j.queue == "discogs" and j.state in ["available", "scheduled", "executing", "retryable"],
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
    with :ok <- Authorization.authorize(scope, :edit_library),
         %ExternalLink{} <- Discogs.linked("artist", artist_id) do
      queue(artist_id)
      Discogs.broadcast()
    else
      nil -> {:error, "This Artist isn't linked to Discogs."}
      error -> error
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
