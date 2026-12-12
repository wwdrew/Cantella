defmodule Cantella.Discogs.Collection do
  @moduledoc """
  Each User's own Discogs collection and wantlist (#26), read with the
  app's token under the username the User gives. Fetched daily, or when
  the User asks, and kept as last fetched: whatever leaves Discogs leaves
  here on the next fetch. Copies of one release are one item, with every
  folder they're in. Only reads Discogs; files are never touched.

  A collection or wantlist Discogs keeps private, or a username it doesn't
  know, reads as nothing, with the reason kept on the `Account`.

  Each item is compared with the library on hard evidence only: the same
  edition (a Release linked to exactly that Discogs release, directly or
  through MusicBrainz), else the same album (a Release linked to, or
  tagged with, its Master, or another edition in such a Release's Release
  Group), else nothing. Titles never count, nor do Uncatalogued Releases.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Discogs, ExternalLink, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release
  alias Cantella.Discogs.{Account, CollectionItem}

  @lists ["collection", "wantlist"]
  @stale_after_hours 24

  ## The User's account

  @doc "Your collection's copies of exactly this Discogs release."
  def copies_of(%Scope{user: user}, discogs_release_id) do
    Repo.all(
      from i in CollectionItem,
        join: a in assoc(i, :account),
        where: a.user_id == ^user.id and i.list == "collection",
        where: i.discogs_release_id == ^discogs_release_id
    )
  end

  @doc """
  The User's Discogs account, how many items each list holds, and whether
  a fetch is waiting; nil when they haven't given a username.
  """
  def account(%Scope{user: user}) do
    with %Account{} = account <- Repo.get_by(Account, user_id: user.id) do
      counts =
        Repo.all(
          from i in CollectionItem,
            where: i.account_id == ^account.id,
            group_by: i.list,
            select: {i.list, count(i.id)}
        )
        |> Map.new()

      %{
        account: account,
        collection: Map.get(counts, "collection", 0),
        wantlist: Map.get(counts, "wantlist", 0),
        fetching: fetching?(user.id)
      }
    end
  end

  defp fetching?(user_id) do
    Repo.exists?(
      from j in Oban.Job,
        where:
          j.queue in ^Cantella.RateLimit.Lanes.queue_names(:discogs) and
            j.state in ["available", "scheduled", "executing", "retryable"],
        where:
          fragment("?->>'task' = 'collection' AND ?->>'user_id' = ?", j.args, j.args, ^user_id)
    )
  end

  @doc """
  Sets the User's Discogs username and fetches their lists afresh; an
  empty one forgets the account and everything read with it.
  """
  def set_username(%Scope{} = scope, username) do
    username = String.trim(username || "")

    with :ok <- Authorization.authorize(scope, :view_library) do
      current = Repo.get_by(Account, user_id: scope.user.id)

      cond do
        username == "" ->
          if current, do: Repo.delete!(current)
          Discogs.broadcast()

        not Regex.match?(~r/^[\w.\-]{1,64}$/u, username) ->
          {:error, :invalid}

        current && current.username == username ->
          queue(scope.user.id)

        true ->
          Repo.transaction(fn ->
            if current, do: Repo.delete!(current)
            Repo.insert!(%Account{user_id: scope.user.id, username: username})
          end)

          queue(scope.user.id)
          Discogs.broadcast()
      end
    end
  end

  @doc "Refresh now: fetches the User's lists again."
  def refresh_now(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library),
         %Account{} <- Repo.get_by(Account, user_id: scope.user.id) do
      queue(scope.user.id)
      Discogs.broadcast()
    else
      nil -> :ok
      error -> error
    end
  end

  ## Compared with the library

  @statuses [:edition, :album, :none]

  @doc """
  A list's items, each with its status (`:edition`, `:album` or `:none`)
  and the Releases behind it. The collection puts what isn't here first;
  the wantlist puts what already is. Narrowed by `:status` and, in the
  collection, `:folder`.
  """
  def items(%Scope{user: user}, list, filters \\ %{}) when list in @lists do
    rows =
      Repo.all(
        from i in CollectionItem,
          join: a in Account,
          on: a.id == i.account_id,
          where: a.user_id == ^user.id and i.list == ^list,
          order_by: [i.artist, i.title, i.year, i.discogs_release_id]
      )
      |> compare()

    order = if list == "collection", do: Enum.reverse(@statuses), else: @statuses

    rows
    |> Enum.filter(
      &(filters[:status] in [nil, &1.status] and
          (filters[:folder] in [nil, ""] or filters[:folder] in &1.item.folders))
    )
    |> Enum.sort_by(&Enum.find_index(order, fn s -> s == &1.status end))
  end

  @doc "How many of a list's items have each status."
  def counts(%Scope{} = scope, list) when list in @lists do
    counts = scope |> items(list) |> Enum.frequencies_by(& &1.status)
    Map.new(@statuses, &{&1, Map.get(counts, &1, 0)})
  end

  @doc "The folders the User's collection is in."
  def folders(%Scope{user: user}) do
    Repo.all(
      from i in CollectionItem,
        join: a in Account,
        on: a.id == i.account_id,
        where: a.user_id == ^user.id and i.list == "collection",
        select: fragment("DISTINCT unnest(?)", i.folders)
    )
    |> Enum.sort()
  end

  @doc """
  How an item's status reads. A download can't be ripped, so it reads as
  the wantlist does.
  """
  def status_label(%CollectionItem{list: "collection", digital: false}, status) do
    case status do
      :edition -> "Ripped"
      :album -> "You have another edition, not a rip of this one"
      :none -> "Not ripped"
    end
  end

  def status_label(%CollectionItem{list: "collection"}, status) do
    case status do
      :edition -> "In your library"
      :album -> "You have another edition"
      :none -> "Not in your library"
    end
  end

  def status_label(%CollectionItem{list: "wantlist"}, status) do
    case status do
      :edition -> "You already have this edition"
      :album -> "You have another edition"
      :none -> "Not in your library"
    end
  end

  @doc """
  The User's collection and wantlist items by the Discogs keys a
  Discography checklist entry carries: `{"master", id}` for an item with
  a Master, `{"release", id}` for every item.
  """
  def by_key(%Scope{user: user}) do
    Repo.all(
      from i in CollectionItem,
        join: a in Account,
        on: a.id == i.account_id,
        where: a.user_id == ^user.id
    )
    |> Enum.flat_map(fn item ->
      [
        {"release", item.discogs_release_id}
        | if(item.master_id, do: [{"master", item.master_id}], else: [])
      ]
      |> Enum.map(&{&1, item})
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  @doc """
  The User's collection items of a Release's album: the same edition, or
  another edition of it.
  """
  def for_release(%Scope{} = scope, release_id) do
    scope
    |> items("collection")
    |> Enum.filter(fn row -> Enum.any?(row.releases, &(&1.id == release_id)) end)
  end

  @doc ~S"""
  The media an item comes on, as Discogs names them ("Vinyl", "CD"), with
  "Download" for a file.
  """
  def media(%CollectionItem{formats: nil}), do: []

  def media(%CollectionItem{formats: formats}) do
    formats
    |> String.split(" + ")
    |> Enum.map(fn format ->
      format |> String.split(",") |> hd() |> String.replace(~r/^\d+×/u, "") |> String.trim()
    end)
    |> Enum.map(&if(&1 == "File", do: "Download", else: &1))
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp compare(items) do
    {editions, masters, groups} = evidence()

    Enum.map(items, fn item ->
      edition = Map.get(editions, item.discogs_release_id, [])

      album =
        if item.master_id do
          by_master = Map.get(masters, item.master_id, [])

          siblings =
            for r <- by_master ++ edition,
                r.release_group_id,
                sibling <- Map.get(groups, r.release_group_id, []),
                do: sibling

          Enum.uniq_by(by_master ++ siblings, & &1.id)
        else
          []
        end

      cond do
        edition != [] -> %{item: item, status: :edition, releases: edition}
        album != [] -> %{item: item, status: :album, releases: album}
        true -> %{item: item, status: :none, releases: []}
      end
    end)
  end

  # Releases by the Discogs release they're linked to (directly, or as the
  # MusicBrainz release they're linked to says), by the Master their link
  # or tags name, and by Release Group. Uncatalogued Releases never count.
  defp evidence do
    releases =
      Repo.all(from r in Release, where: is_nil(r.uncatalogued_kind), order_by: r.title)
      |> Map.new(&{&1.id, &1})

    links =
      Repo.all(
        from l in ExternalLink,
          where: l.subject_type == "release" and l.status == :linked,
          where: l.source in ["discogs", "musicbrainz"]
      )
      |> Enum.filter(&Map.has_key?(releases, &1.subject_id))

    by = fn pairs ->
      pairs
      |> Enum.reject(fn {key, _} -> key in [nil, "", "0"] end)
      |> Enum.uniq()
      |> Enum.group_by(&elem(&1, 0), &releases[elem(&1, 1)])
    end

    editions =
      by.(
        for l <- links do
          case l.source do
            "discogs" -> {l.external_id, l.subject_id}
            "musicbrainz" -> {stringify(l.details["discogs_release_id"]), l.subject_id}
          end
        end
      )

    masters =
      by.(
        for(
          l <- links,
          l.source == "discogs",
          master <- [l.details["master_id"], get_in(l.details, ["facts", "master_id"])],
          do: {stringify(master), l.subject_id}
        ) ++ for(r <- Map.values(releases), do: {r.discogs_master_id, r.id})
      )

    groups =
      releases
      |> Map.values()
      |> Enum.filter(& &1.release_group_id)
      |> Enum.group_by(& &1.release_group_id)

    {editions, masters, groups}
  end

  defp stringify(nil), do: nil
  defp stringify(value), do: to_string(value)

  ## Fetching

  defp queue(user_id) do
    if Discogs.configured?() do
      username = Repo.one(from a in Account, where: a.user_id == ^user_id, select: a.username)

      Discogs.queue(
        %{"task" => "collection", "user_id" => user_id},
        "Discogs · collection of #{username}",
        2,
        unique: true
      )
    end

    :ok
  end

  @doc "Queues every account never fetched or not fetched for a day."
  def queue_due do
    stale = DateTime.add(DateTime.utc_now(), -@stale_after_hours, :hour)

    Repo.all(
      from a in Account,
        where: is_nil(a.refreshed_at) or a.refreshed_at < ^stale,
        select: a.user_id
    )
    |> Enum.each(&queue/1)
  end

  @doc false
  def refresh(user_id) do
    with %Account{} = account <- Repo.get_by(Account, user_id: user_id),
         true <- Discogs.configured?() do
      user = URI.encode(account.username, &URI.char_unreserved?/1)

      fetched = %{
        "collection" =>
          with {:ok, entries} <-
                 fetch_all("/users/#{user}/collection/folders/0/releases", "releases") do
            {:ok, collection_rows(entries, folder_names(user))}
          end,
        "wantlist" =>
          with {:ok, entries} <- fetch_all("/users/#{user}/wants", "wants") do
            {:ok, Enum.map(entries, &wantlist_row/1)}
          end
      }

      case Enum.find(
             Map.values(fetched),
             &match?({:error, e} when e not in [:private, :not_found], &1)
           ) do
        nil -> store(account, fetched)
        error -> error
      end
    else
      _ -> :ok
    end
  end

  defp fetch_all(path, key, page \\ 1, acc \\ []) do
    case Discogs.get(path, [per_page: 100, page: page], private: true) do
      {:ok, %{^key => entries} = body} when is_list(entries) ->
        acc = acc ++ entries

        if page < (get_in(body, ["pagination", "pages"]) || 1),
          do: fetch_all(path, key, page + 1, acc),
          else: {:ok, acc}

      {:ok, _other} ->
        {:ok, acc}

      error ->
        error
    end
  end

  # Folder names by ID; none when Discogs won't say.
  defp folder_names(user) do
    case Discogs.get("/users/#{user}/collection/folders", [], private: true) do
      {:ok, %{"folders" => folders}} -> Map.new(folders, &{&1["id"], &1["name"]})
      _ -> %{}
    end
  end

  defp collection_rows(entries, folders) do
    entries
    |> Enum.group_by(&get_in(&1, ["basic_information", "id"]))
    |> Enum.reject(fn {id, _} -> is_nil(id) end)
    |> Enum.map(fn {_id, [first | _] = copies} ->
      first
      |> row()
      |> Map.merge(%{
        list: "collection",
        copies: length(copies),
        folders:
          copies
          |> Enum.map(&folders[&1["folder_id"]])
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq()
          |> Enum.sort(),
        added_at:
          copies
          |> Enum.map(&added_at/1)
          |> Enum.reject(&is_nil/1)
          |> Enum.min(DateTime, fn -> nil end)
      })
    end)
  end

  defp wantlist_row(entry) do
    entry
    |> row()
    |> Map.merge(%{
      list: "wantlist",
      notes: if(entry["notes"] in [nil, ""], do: nil, else: entry["notes"]),
      added_at: added_at(entry)
    })
  end

  defp row(entry) do
    info = entry["basic_information"] || %{}
    formats = info["formats"] || []

    %{
      discogs_release_id: "#{info["id"] || entry["id"]}",
      master_id: if(info["master_id"] in [nil, 0], do: nil, else: "#{info["master_id"]}"),
      title: info["title"] || "Untitled",
      artist: Discogs.credit(info["artists"]),
      year: if(info["year"] in [nil, 0], do: nil, else: info["year"]),
      thumb: Discogs.image(info["cover_image"]) || Discogs.image(info["thumb"]),
      formats: formats_label(formats),
      digital: Enum.any?(formats, &(&1["name"] == "File")),
      folders: [],
      copies: 1,
      notes: nil
    }
  end

  # As Discogs shows them: "2×Vinyl, LP, Album + CD".
  defp formats_label([]), do: nil

  defp formats_label(formats) do
    Enum.map_join(formats, " + ", fn f ->
      qty = if f["qty"] in [nil, "", "1"], do: "", else: "#{f["qty"]}×"
      qty <> Enum.join([f["name"] | f["descriptions"] || []] |> Enum.reject(&is_nil/1), ", ")
    end)
  end

  defp added_at(%{"date_added" => date}) when is_binary(date) do
    case DateTime.from_iso8601(date) do
      {:ok, dt, _} -> DateTime.truncate(dt, :second)
      _ -> nil
    end
  end

  defp added_at(_), do: nil

  # Each list as fetched replaces what was there; one Discogs won't show
  # reads as empty, and the account says why.
  defp store(account, fetched) do
    now = DateTime.utc_now()

    problem =
      case {fetched["collection"], fetched["wantlist"]} do
        {{:error, :not_found}, _} -> "not_found"
        {_, {:error, :not_found}} -> "not_found"
        {{:error, :private}, {:error, :private}} -> "private"
        {{:error, :private}, _} -> "collection_private"
        {_, {:error, :private}} -> "wantlist_private"
        _ -> nil
      end

    Repo.transaction(fn ->
      for list <- @lists do
        Repo.delete_all(
          from i in CollectionItem, where: i.account_id == ^account.id and i.list == ^list
        )

        with {:ok, rows} <- fetched[list] do
          rows
          |> Enum.map(
            &Map.merge(&1, %{
              id: Ecto.UUID.generate(),
              account_id: account.id,
              inserted_at: now,
              updated_at: now
            })
          )
          |> Enum.chunk_every(500)
          |> Enum.each(&Repo.insert_all(CollectionItem, &1))
        end
      end

      account
      |> Ecto.Changeset.change(refreshed_at: now, problem: problem)
      |> Repo.update!()
    end)

    Discogs.broadcast()
  end
end
