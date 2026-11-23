defmodule Cantella.Tagging.History do
  @moduledoc false
  # Tag Change listing, lookup, and PubSub.

  import Ecto.Query

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Tagging.{TagChange, TagChangeFile}

  @pubsub Cantella.PubSub

  @doc """
  A page of Tag Changes, newest first, with their files' statuses.
  `filter: :unwritten` keeps those with files still waiting (unwritten or
  in conflict).
  """
  def list_changes(%Scope{} = scope, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      per_page = 50
      page = max(Keyword.get(opts, :page, 1), 1)
      query = from c in TagChange, order_by: [desc: c.inserted_at]

      query =
        case opts[:filter] do
          :unwritten ->
            waiting =
              from f in TagChangeFile,
                where: f.status in [:unwritten, :conflict],
                select: f.tag_change_id

            where(query, [c], c.id in subquery(waiting))

          _ ->
            query
        end

      total = Repo.aggregate(query, :count)

      entries =
        Repo.all(
          from c in query,
            offset: ^((page - 1) * per_page),
            limit: ^per_page,
            preload: [:user, :files]
        )

      {:ok,
       %{
         entries: entries,
         page: page,
         total_pages: max(div(total + per_page - 1, per_page), 1),
         total: total
       }}
    end
  end

  @doc "A Tag Change with its files, each with its Audio File."
  def get_change!(id),
    do: TagChange |> Repo.get!(id) |> Repo.preload([:user, files: [audio_file: :storage_root]])

  @doc "A Tag Change, or nil when there's none with that id (or it isn't one)."
  def get_change(id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %TagChange{} = change <- Repo.get(TagChange, id) do
      Repo.preload(change, [:user, files: [audio_file: :storage_root]])
    else
      _ -> nil
    end
  end

  @doc "The Release's most recent Tag Change (or Move into it), or nil."
  def latest_change(release_id) do
    Repo.one(
      from c in TagChange,
        where:
          c.release_id == ^release_id or
            (c.kind == :move and fragment("?->>'to' = ?", c.details, ^release_id)),
        order_by: [desc: c.inserted_at],
        limit: 1,
        preload: [:files]
    )
  end

  @doc "Subscribes to `{:tag_change, change}` for a Release's Tag Changes."
  def subscribe(release_id), do: Phoenix.PubSub.subscribe(@pubsub, topic(release_id))

  @doc false
  def broadcast_change(change), do: broadcast(change)

  def broadcast(%TagChange{} = change) do
    if change.release_id,
      do: Phoenix.PubSub.broadcast(@pubsub, topic(change.release_id), {:tag_change, change})

    # A Move also shows on the Release it moved tracks to.
    if change.kind == :move and change.details["to"],
      do: Phoenix.PubSub.broadcast(@pubsub, topic(change.details["to"]), {:tag_change, change})

    if change.artist_id,
      do: Phoenix.PubSub.broadcast(@pubsub, artist_topic(change.artist_id), {:tag_change, change})

    :ok
  end

  @doc "Subscribes to `{:tag_change, change}` for Tag Changes made on an Artist."
  def subscribe_artist(artist_id), do: Phoenix.PubSub.subscribe(@pubsub, artist_topic(artist_id))

  defp artist_topic(artist_id), do: "tag_changes:artist:#{artist_id}"
  defp topic(release_id), do: "tag_changes:#{release_id}"
end
