defmodule Cantella.Acquisition.Wanting do
  @moduledoc """
  Wanted (#121, decision 5), as Lidarr's monitoring. Wanting a
  Discography entry, or one edition of it, searches every indexer for it
  straight away and grabs the best result its Download Rules allow, with
  no one asked: wanting it approved that. Indexers' feeds are read every
  15 minutes for anything Wanted (Lidarr's RSS Sync). An entry stays
  Wanted until an Import brings it into the library.

  An Artist's `wanted_mode` wants their entries for them: all missing
  ones the Metadata Profile counts, only those that appear from now on,
  or only the latest.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.{Scope, User}
  alias Cantella.Acquisition
  alias Cantella.Acquisition.{ArtistSetting, Download, Rules, Wanted, Worker}
  alias Cantella.Catalogue.Artist

  ## Wanting

  @doc """
  Wants an entry: `%{artist_id, source, item_type, item_id, title, year,
  edition_type, edition_id, edition_title}`, and searches for it.
  Wanting it again is harmless; wanting a fulfilled one wants it again.
  """
  def want(%Scope{} = scope, attrs) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      wanted =
        Repo.insert!(
          struct(Wanted, Map.merge(attrs, %{added_by_id: scope.user.id, fulfilled_at: nil})),
          on_conflict: {:replace, [:fulfilled_at, :title, :edition_title, :updated_at]},
          conflict_target: [:artist_id, :item_type, :item_id, :edition_id],
          returning: true
        )

      queue_search(wanted)
      Acquisition.broadcast()
      {:ok, wanted}
    end
  end

  def unwant(%Scope{} = scope, wanted_id) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.delete_all(from w in Wanted, where: w.id == ^wanted_id)
      Acquisition.broadcast()
      :ok
    end
  end

  @doc "How many Wanted entries still wait for a Release."
  def waiting_count,
    do:
      Repo.aggregate(
        from(w in Wanted, where: is_nil(w.fulfilled_at) and is_nil(w.release_id)),
        :count
      )

  @doc "An Artist's Wanted entries not yet fulfilled, by `{item_type, item_id, edition_id}`."
  def for_artist(artist_id), do: Map.get(for_artists([artist_id]), artist_id, %{})

  @doc "`for_artist/1` for many Artists at once: `%{artist_id => entries}`."
  def for_artists(artist_ids) do
    Repo.all(from w in Wanted, where: w.artist_id in ^artist_ids and is_nil(w.fulfilled_at))
    |> Enum.group_by(& &1.artist_id)
    |> Map.new(fn {artist_id, rows} ->
      {artist_id, Map.new(rows, &{{&1.item_type, &1.item_id, &1.edition_id}, &1})}
    end)
  end

  @doc """
  The Wanted entry for a Discography entry, by any of its keys: an album
  both sources list is one entry, and may have been Wanted as either.
  """
  def entry_wanted(wanted, entry, edition_id \\ nil) do
    entry
    |> Map.get(:keys, [{entry.item.item_type, entry.item.discogs_id}])
    |> Enum.find_value(fn {type, id} -> wanted[{type, id, edition_id}] end)
  end

  @doc "Wanted → Missing: everything Wanted not in the library yet."
  def missing(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok,
       Repo.all(
         from w in Wanted,
           join: a in assoc(w, :artist),
           # Held below the cutoff is Cutoff Unmet (#124), not missing.
           where: is_nil(w.fulfilled_at) and is_nil(w.release_id),
           order_by: [a.name, asc_nulls_last: w.year, asc: w.title],
           preload: [artist: a]
       )}
    end
  end

  @doc """
  What's on its way, for the Overview (#169): the Wanted entries not yet
  held, newest first, each with its cover from Discogs when it has one and
  the Download under way for it, if any: `[%{wanted, thumb, download}]`.
  """
  def coming(%Scope{} = scope, limit) do
    with {:ok, missing} <- missing(scope) do
      wanted = missing |> Enum.sort_by(& &1.inserted_at, {:desc, DateTime}) |> Enum.take(limit)
      ids = Enum.map(wanted, & &1.id)

      downloads =
        Repo.all(
          from d in Download,
            where: d.wanted_id in ^ids and d.status in ^Download.active(),
            order_by: [desc: d.inserted_at]
        )
        |> Enum.group_by(& &1.wanted_id)

      keys = for w <- wanted, w.item_type in ["master", "release"], do: w.item_id

      thumbs =
        Repo.all(
          from g in Cantella.Catalogue.ReleaseGroup,
            join: l in Cantella.ExternalLink,
            on: l.subject_id == g.id and l.subject_type == "release_group",
            where: l.source == "discogs" and l.status == :linked,
            where: l.external_id in ^keys and not is_nil(g.thumb),
            select: {{fragment("?->>'resource'", l.details), l.external_id}, g.thumb}
        )
        |> Map.new()

      {:ok,
       for w <- wanted do
         %{
           wanted: w,
           thumb: thumbs[{w.item_type, w.item_id}],
           download: List.first(downloads[w.id] || [])
         }
       end}
    end
  end

  @doc """
  Takes off the list what the library has come to hold some other way than
  a Download: scanned in, copied in, or only matched after it was Wanted.
  An edition asked for by name stays, as does anything still on its way or
  opted in to an upgrade (it has its `release_id`). Run before anything is
  searched for, so nothing held is downloaded again.
  """
  def settle(artist_id \\ nil) do
    query =
      from w in Wanted,
        where: is_nil(w.fulfilled_at) and is_nil(w.release_id) and is_nil(w.edition_id),
        preload: :added_by

    query = if artist_id, do: where(query, [w], w.artist_id == ^artist_id), else: query
    waiting = Repo.all(query)

    # The checklist is read as somebody; what's owned is the same for all.
    with %User{} = user <- Enum.find_value(waiting, & &1.added_by) do
      held = held_entries(Scope.for_user(user), Enum.uniq(Enum.map(waiting, & &1.artist_id)))

      ids =
        for w <- waiting,
            MapSet.member?(held, {w.artist_id, {w.item_type, w.item_id}}),
            not on_its_way?(w),
            do: w.id

      if ids != [] do
        Repo.update_all(from(w in Wanted, where: w.id in ^ids),
          set: [fulfilled_at: DateTime.utc_now()]
        )

        Acquisition.broadcast()
      end
    end

    :ok
  end

  # A Download still moving. One waiting for an Editor to import it doesn't
  # make a held album missing: it stays on the Downloads page.
  defp on_its_way?(wanted) do
    statuses = Download.active() ++ [:completed, :checking, :importing]

    Repo.exists?(from d in Download, where: d.wanted_id == ^wanted.id and d.status in ^statuses)
  end

  # Discography entries with files in the library, under each of their keys.
  defp held_entries(scope, artist_ids) do
    for {artist_id, %{sections: sections}} <-
          Cantella.Discogs.Checklist.checklists(scope, artist_ids),
        {_kind, entries} <- sections,
        entry <- entries,
        Enum.any?(entry.owned, &Cantella.Acquisition.Upgrades.held(&1.id)),
        key <- Map.get(entry, :keys, [{entry.item.item_type, entry.item.discogs_id}]),
        into: MapSet.new(),
        do: {artist_id, key}
  end

  @doc "Marks a Download's Wanted entry fulfilled, once it's imported."
  def fulfil(%Download{wanted_id: nil}), do: :ok

  def fulfil(%Download{wanted_id: id}) do
    Repo.update_all(from(w in Wanted, where: w.id == ^id),
      set: [fulfilled_at: DateTime.utc_now()]
    )

    :ok
  end

  ## Searching

  def queue_search(%Wanted{id: id}),
    do: Oban.insert(Worker.new(%{"task" => "search_wanted", "wanted_id" => id}))

  @doc """
  An Editor's "Search" for one Wanted entry still waiting: it may grab
  the best result, so Viewers can't. `{:ok, wanted}`, or `{:error,
  :unauthorized | :not_found}`.
  """
  def search(%Scope{} = scope, wanted_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, id} <- Ecto.UUID.cast(wanted_id),
         %Wanted{fulfilled_at: nil} = wanted <- Repo.get(Wanted, id),
         {:ok, _job} <- queue_search(wanted) do
      {:ok, wanted}
    else
      {:error, :unauthorized} = error -> error
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Searches for everything Wanted, missing or below its cutoff: when
  Prowlarr is connected or a Download Client added, so what was Wanted
  before there was anywhere to search, or anything to download with, is
  looked for now.
  """
  def search_everything do
    from(w in Wanted, where: is_nil(w.fulfilled_at))
    |> Repo.all()
    |> Enum.each(&queue_search/1)
  end

  @doc "Searches for everything Wanted, as Lidarr's Search All Missing."
  def search_all(%Scope{} = scope) do
    with {:ok, wanted} <- missing(scope), :ok <- Authorization.authorize(scope, :edit_library) do
      Enum.each(wanted, &queue_search/1)
      {:ok, length(wanted)}
    end
  end

  @doc "Searches for just these Wanted entries, such as one artist's."
  def search_entries(%Scope{} = scope, entries) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Enum.each(entries, &queue_search/1)
      {:ok, length(entries)}
    end
  end

  @doc """
  Searches every indexer for one Wanted entry and grabs the best result
  its Download Rules allow, unless it's already being downloaded.
  """
  def search(%Wanted{} = wanted) do
    :ok = settle(wanted.artist_id)

    wanted = Repo.preload(Repo.reload(wanted) || wanted, [:artist, :added_by])

    outcome =
      cond do
        wanted.fulfilled_at ->
          nil

        busy?(wanted) ->
          "Already being downloaded"

        not Acquisition.indexers?() and Cantella.Acquisition.Soulseek.client() == nil ->
          "Nowhere to search: no indexers, and slskd wasn't connected"

        true ->
          %{results: results} =
            Acquisition.search_indexers(%{artist: wanted.artist.name, album: wanted.title},
              automatic: true
            )

          grab_best(wanted, results)
      end

    if outcome do
      now = DateTime.utc_now()

      wanted
      |> Ecto.Changeset.change(
        searched_at: now,
        last_result: outcome,
        soulseek_searched_at:
          if(Acquisition.soulseek_automatic?() and Cantella.Acquisition.Soulseek.client(),
            do: now,
            else: wanted.soulseek_searched_at
          )
      )
      |> Repo.update!()

      Acquisition.broadcast()
    end

    :ok
  end

  defp busy?(wanted) do
    Repo.exists?(
      from d in Download,
        where:
          d.wanted_id == ^wanted.id and d.status not in [:imported, :ignored, :failed, :removed]
    )
  end

  defp grab_best(wanted, results) do
    # A Soulseek folder is grabbed by itself only if it's the tracklist.
    tracklists =
      if Enum.any?(results, & &1.soulseek),
        do: Cantella.Acquisition.Tracklists.for_target(Wanted.target(wanted)),
        else: nil

    judged =
      results
      |> Rules.judge(Rules.profiles(wanted.artist_id), wanted.edition_title, tracklists)
      |> Enum.map(&better_than_held(&1, wanted.held_quality))

    case Enum.find(judged, & &1.ok) do
      nil when results == [] ->
        "Nothing found"

      nil ->
        "Found #{length(results)}, but none fits the Download Rules"

      best ->
        case scope(wanted) do
          {:ok, scope} ->
            target = wanted |> Wanted.target() |> Map.put(:automatic, true)

            case Acquisition.grab(scope, best.result, target) do
              {:ok, _download} -> "Grabbed “#{best.result.title}”"
              {:error, message} when is_binary(message) -> message
              {:error, _} -> "Couldn't grab it"
            end

          {:error, message} ->
            message
        end
    end
  end

  # An upgrade (#124) is only worth grabbing if it's better than what's held.
  defp better_than_held(judged, nil), do: judged

  defp better_than_held(judged, held) do
    if Cantella.Acquisition.Upgrades.better?(judged.quality, held),
      do: judged,
      else: %{
        judged
        | ok: false,
          reasons: judged.reasons ++ ["not better than the #{Rules.quality_name(held)} held"]
      }
  end

  # Automatic grabs are made as whoever wanted it.
  defp scope(wanted) do
    case wanted.added_by do
      %User{} = user ->
        scope = Scope.for_user(user)

        if Authorization.can?(scope, :edit_library),
          do: {:ok, scope},
          else: {:error, "#{user.username}, who wanted it, can no longer change the library"}

      nil ->
        {:error, "Whoever wanted it is no longer a User"}
    end
  end

  ## Soulseek, which has no feed

  @doc """
  Searches Soulseek again for each Wanted entry that's due (#131,
  decision 5): daily for its first week Wanted, every 3 days to a month,
  then weekly. Searches queue one at a time behind `Soulseek.Lock`.
  """
  def soulseek_sweep do
    if Acquisition.soulseek_automatic?() and Cantella.Acquisition.Soulseek.client() do
      :ok = settle()
      now = DateTime.utc_now()

      Repo.all(from(w in Wanted, where: is_nil(w.fulfilled_at), preload: [:artist, :added_by]))
      |> Enum.filter(&soulseek_due?(&1, now))
      |> Enum.reject(&busy?/1)
      |> Enum.each(&search_soulseek(&1, now))
    end

    :ok
  end

  @doc false
  def soulseek_due?(%Wanted{soulseek_searched_at: nil}, _now), do: true

  def soulseek_due?(%Wanted{soulseek_searched_at: last, inserted_at: wanted_at}, now) do
    days_wanted = DateTime.diff(now, wanted_at, :day)

    every =
      cond do
        days_wanted < 7 -> 1
        days_wanted < 30 -> 3
        true -> 7
      end

    DateTime.diff(now, last, :second) >= every * 86_400 - 3600
  end

  defp search_soulseek(wanted, now) do
    %{results: results} =
      Acquisition.search_indexers(%{artist: wanted.artist.name, album: wanted.title},
        only: :soulseek
      )

    outcome = grab_best(wanted, results)

    wanted
    |> Ecto.Changeset.change(
      soulseek_searched_at: now,
      searched_at: now,
      last_result: outcome <> " on Soulseek"
    )
    |> Repo.update!()

    Acquisition.broadcast()
  end

  ## Feeds

  @doc """
  Reads every music indexer's feed of new uploads (Lidarr's RSS Sync)
  and grabs, for each Wanted entry it has something for, the best result
  the Download Rules allow.
  """
  def rss_sync do
    :ok = settle()

    with true <- Acquisition.indexers?(),
         [_ | _] = wanted <-
           Repo.all(
             from(w in Wanted, where: is_nil(w.fulfilled_at), preload: [:artist, :added_by])
           ) do
      %{results: results} = Acquisition.search_indexers(:feed)

      for entry <- wanted, not busy?(entry) do
        case Enum.filter(results, &for?(&1, entry)) do
          [] -> :ok
          found -> grab_best(entry, found) |> record(entry)
        end
      end
    end

    :ok
  end

  defp record(outcome, wanted) do
    if String.starts_with?(outcome, "Grabbed") do
      wanted
      |> Ecto.Changeset.change(
        searched_at: DateTime.utc_now(),
        last_result: outcome <> " from a feed"
      )
      |> Repo.update!()

      Acquisition.broadcast()
    end
  end

  # Whether a feed's result names a Wanted entry's artist and album.
  defp for?(result, wanted) do
    title = words(result.title)
    contains?(title, words(wanted.artist.name)) and contains?(title, words(wanted.title))
  end

  defp words(text),
    do:
      " " <>
        (text |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}]+/u, " ") |> String.trim()) <>
        " "

  defp contains?(haystack, needle), do: needle != "  " and String.contains?(haystack, needle)

  ## An Artist's settings

  @doc "An Artist's acquisition settings, or the defaults."
  def setting(artist_id),
    do: Repo.get(ArtistSetting, artist_id) || %ArtistSetting{artist_id: artist_id}

  @doc """
  Saves an Artist's settings: `wanted_mode`, profiles and Import Storage
  Root (each nil for the library's). Changing what's Wanted applies it
  straight away.
  """
  def set_artist(%Scope{} = scope, artist_id, attrs) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Artist{} <- Repo.get(Artist, artist_id) || {:error, :not_found} do
      setting = setting(artist_id)
      attrs = Map.new(attrs, fn {k, v} -> {to_string(k), if(v == "", do: nil, else: v)} end)
      mode = attrs["wanted_mode"] || setting.wanted_mode

      if mode not in ArtistSetting.modes(), do: throw(:invalid)

      changes =
        %{
          wanted_mode: mode,
          quality_profile_id: Map.get(attrs, "quality_profile_id", setting.quality_profile_id),
          release_profile_id: Map.get(attrs, "release_profile_id", setting.release_profile_id),
          metadata_profile_id: Map.get(attrs, "metadata_profile_id", setting.metadata_profile_id),
          lossless_root_id: Map.get(attrs, "lossless_root_id", setting.lossless_root_id),
          lossy_root_id: Map.get(attrs, "lossy_root_id", setting.lossy_root_id)
        }
        |> Map.merge(
          if mode != setting.wanted_mode,
            do: %{wanted_mode_at: DateTime.utc_now(), set_by_id: scope.user.id},
            else: %{}
        )

      setting
      |> Ecto.Changeset.change(changes)
      |> Repo.insert_or_update!()

      if mode != setting.wanted_mode, do: apply_mode(artist_id)
      Acquisition.broadcast()
      :ok
    end
  catch
    :invalid -> {:error, :invalid}
  end

  @doc "Queues `apply_mode/1` for an Artist whose entries are Wanted for them."
  def queue_apply(artist_id) do
    if Repo.exists?(
         from s in ArtistSetting, where: s.artist_id == ^artist_id and s.wanted_mode != "none"
       ),
       do: Oban.insert(Worker.new(%{"task" => "apply_wanted", "artist_id" => artist_id}))

    :ok
  end

  @doc """
  Wants an Artist's Discography entries as their `wanted_mode` says:
  missing ones of the kinds their Metadata Profile counts, and not ones
  marked Not interested. Run when the mode is set and whenever their
  Discography is fetched again, so `"future"` catches new releases.
  """
  def apply_mode(artist_id) do
    with %ArtistSetting{wanted_mode: mode, set_by: %User{} = user} = setting when mode != "none" <-
           ArtistSetting |> Repo.get(artist_id) |> Repo.preload(:set_by),
         scope = Scope.for_user(user),
         true <- Authorization.can?(scope, :edit_library),
         %{sections: sections} <- Cantella.Discogs.Checklist.checklist(scope, artist_id) do
      kinds = Rules.profiles(artist_id).metadata
      kinds = if kinds, do: kinds.kinds, else: ~w(album ep)

      entries = for {_kind, entries} <- sections, entry <- entries, do: entry

      missing =
        for {kind, entries} <- sections,
            kind && to_string(kind) in kinds,
            entry <- entries,
            entry.owned == [] and not entry.not_interested,
            do: entry

      chosen =
        case mode do
          "all" ->
            missing

          "future" ->
            Enum.filter(missing, &new_since?(&1.item, setting.wanted_mode_at))

          "latest" ->
            missing
            |> Enum.filter(& &1.item.year)
            |> Enum.max_by(& &1.item.year, fn -> nil end)
            |> List.wrap()
        end

      wanted = for_artist(artist_id)
      merge_duplicates(entries, wanted)

      for entry <- chosen, !entry_wanted(wanted, entry), item = entry.item do
        want(scope, %{
          artist_id: artist_id,
          source: if(item.item_type == "release-group", do: "musicbrainz", else: "discogs"),
          item_type: item.item_type,
          item_id: item.discogs_id,
          title: item.title,
          year: item.year
        })
      end
    end

    :ok
  end

  # An album Wanted under both sources' keys, as it was when one source's
  # Discography arrived before the other's: the oldest is kept, and the
  # others go unless they've been downloaded for.
  defp merge_duplicates(entries, wanted) do
    for entry <- entries,
        [_keep | extra] <-
          [
            entry
            |> Map.get(:keys, [])
            |> Enum.map(fn {type, id} -> wanted[{type, id, nil}] end)
            |> Enum.reject(&is_nil/1)
            |> Enum.sort_by(& &1.inserted_at, DateTime)
          ],
        duplicate <- extra,
        not Repo.exists?(from d in Download, where: d.wanted_id == ^duplicate.id) do
      Repo.delete!(duplicate)
    end
  end

  # Whether an entry first appeared in the Discography after `at`.
  defp new_since?(item, at) do
    case Map.get(item, :inserted_at) do
      %DateTime{} = seen -> DateTime.compare(seen, at) == :gt
      _ -> false
    end
  end
end
