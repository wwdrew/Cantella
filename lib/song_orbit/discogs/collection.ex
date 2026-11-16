defmodule SongOrbit.Discogs.Collection do
  @moduledoc """
  Each User's own Discogs collection and wantlist (#26), read with the
  app's token under the username the User gives. Fetched daily, or when
  the User asks, and kept as last fetched: whatever leaves Discogs leaves
  here on the next fetch. Copies of one release are one item, with every
  folder they're in. Only reads Discogs; files are never touched.

  A collection or wantlist Discogs keeps private, or a username it doesn't
  know, reads as nothing, with the reason kept on the `Account`.
  """

  import Ecto.Query

  alias SongOrbit.{Authorization, Discogs, Repo}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Discogs.{Account, CollectionItem}

  @lists ["collection", "wantlist"]
  @stale_after_hours 24

  ## The User's account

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
          j.queue == "discogs" and j.state in ["available", "scheduled", "executing", "retryable"],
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
      artist: artist(info["artists"] || []),
      year: if(info["year"] in [nil, 0], do: nil, else: info["year"]),
      thumb: Discogs.image(info["cover_image"]) || Discogs.image(info["thumb"]),
      formats: formats_label(formats),
      digital: Enum.any?(formats, &(&1["name"] == "File")),
      folders: [],
      copies: 1,
      notes: nil
    }
  end

  # "Shining (2)" is Discogs' way to tell artists apart, not the name.
  defp artist([]), do: nil

  defp artist(artists) do
    artists
    |> Enum.with_index()
    |> Enum.map_join(fn {a, i} ->
      name = if a["anv"] in [nil, ""], do: a["name"] || "", else: a["anv"]
      name = String.replace(name, ~r/\s*\(\d+\)$/, "")
      join = a["join"] |> to_string() |> String.trim()

      cond do
        i == length(artists) - 1 -> name
        join in ["", ","] -> name <> ", "
        true -> name <> " " <> join <> " "
      end
    end)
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
