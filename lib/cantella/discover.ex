defmodule Cantella.Discover do
  @moduledoc """
  Discover (#156): music you don't have, from your own library.

  Gaps is every artist you hold missing something from their
  Discography, closest to complete first.

  New is an inbox of albums that newly appeared in the Discography lists
  of artists you hold: anything a refresh found that the lists didn't
  have before. Each stays until the User Wants it, marks it Not
  interested, or marks it Seen; each User's Seen are their own.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Discogs, MusicBrainz, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Acquisition.Wanting
  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.Discogs.Checklist
  alias Cantella.Discover.Seen

  @topic "discover"

  def subscribe, do: Phoenix.PubSub.subscribe(Cantella.PubSub, @topic)

  @doc false
  def broadcast, do: Phoenix.PubSub.broadcast(Cantella.PubSub, @topic, {:discover, :changed})

  ## New

  @doc """
  What's new for this User: `[%{artist, entries}]`, newest first, each
  entry a Discography checklist entry that newly appeared and isn't held,
  Wanted, Not interested or Seen.
  """
  def new(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      seen = seen(scope)

      found =
        for artist <- Repo.all(from a in Artist, where: a.id in ^candidates()),
            list = Checklist.checklist(scope, artist.id),
            list != nil,
            entries = new_entries(list, seen, Wanting.for_artist(artist.id)),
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
      not entry.not_interested and !Wanting.entry_wanted(wanted, entry) and
      not Enum.any?(entry.keys, &MapSet.member?(seen, &1))
  end

  # Artists you hold a Release by whose lists gained something after
  # their first fetch: only these can have anything new.
  defp candidates do
    [{Discogs.Item, Discogs.Discography}, {MusicBrainz.Item, MusicBrainz.Discography}]
    |> Enum.flat_map(fn {item, discography} ->
      Repo.all(
        from i in item,
          join: d in ^discography,
          on: d.id == i.discography_id,
          where: d.artist_id in subquery(held()),
          group_by: d.artist_id,
          having: max(i.inserted_at) > min(i.inserted_at),
          select: d.artist_id
      )
    end)
    |> Enum.uniq()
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
        for artist <-
              Repo.all(from a in Artist, where: a.id in subquery(held()), order_by: a.name),
            list = Checklist.checklist(scope, artist.id),
            list != nil,
            wanted = Wanting.for_artist(artist.id),
            entries = missing(list, wanted),
            entries != [] do
          %{artist: artist, score: list.score, entries: entries}
        end

      {:ok, Enum.sort_by(found, &(-&1.score.owned / max(&1.score.total, 1)))}
    end
  end

  defp missing(list, wanted) do
    for {_kind, entries} <- list.sections,
        e <- entries,
        e.owned == [] and e.uncatalogued == [] and not e.not_interested,
        do: Map.put(e, :wanted, Wanting.entry_wanted(wanted, e) != nil)
  end

  defp held, do: from(r in Release, where: not is_nil(r.artist_id), select: r.artist_id)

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
