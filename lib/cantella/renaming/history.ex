defmodule Cantella.Renaming.History do
  @moduledoc false
  # Rename listing, lookup, attention, and PubSub.

  import Ecto.Query

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Renaming.{Rename, RenameFile}

  @doc """
  Interrupted Renames not yet undone, for Needs attention. Read in one
  query, so the count always matches the examples.
  """
  def attention do
    interrupted =
      Repo.all(
        from r in Rename,
          as: :rename,
          where: r.status == :interrupted,
          where: not exists(from u in Rename, where: u.undo_of_id == parent_as(:rename).id),
          order_by: [desc: r.inserted_at]
      )

    %{count: length(interrupted), examples: Enum.take(interrupted, 3)}
  end

  @doc """
  How far the Release's Rename still being carried out has got:
  `%{done, total}` over the files it moves, or nil when none is running.
  """
  def progress(release_id) do
    running =
      Repo.one(
        from r in Rename,
          where: r.release_id == ^release_id and r.status in [:pending, :running],
          order_by: [desc: r.inserted_at],
          limit: 1,
          select: r.id
      )

    with id when not is_nil(id) <- running do
      counts =
        Repo.all(
          from f in RenameFile,
            where: f.rename_id == ^id and f.status != :skipped,
            group_by: f.status,
            select: {f.status, count(f.id)}
        )
        |> Map.new()

      total = counts |> Map.values() |> Enum.sum()
      %{done: total - Map.get(counts, :pending, 0), total: total}
    end
  end

  @doc "A page of Renames, newest first, with their files."
  def list(%Scope{} = scope, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      per_page = 50
      page = max(Keyword.get(opts, :page, 1), 1)
      total = Repo.aggregate(Rename, :count)

      entries =
        Repo.all(
          from r in Rename,
            order_by: [desc: r.inserted_at],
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

  @doc "A Rename with its files, user, Release and undos."
  def get!(id) do
    Rename
    |> Repo.get!(id)
    |> Repo.preload([
      :user,
      :release,
      :undo_of,
      :undone_by,
      files: from(f in RenameFile, order_by: [f.from_path])
    ])
    |> Repo.preload(files: :storage_root)
  end

  @doc "The Release's most recent Rename, or nil."
  def latest(release_id) do
    Repo.one(
      from r in Rename,
        where: r.release_id == ^release_id,
        order_by: [desc: r.inserted_at],
        limit: 1,
        preload: [:files]
    )
  end

  @doc "Subscribes to `{:rename, rename}` for a Release's Renames."
  def subscribe(release_id), do: Cantella.Events.subscribe(topic(release_id))

  def broadcast(%Rename{release_id: nil}), do: :ok

  def broadcast(%Rename{} = rename),
    do: Cantella.Events.broadcast(topic(rename.release_id), {:rename, rename})

  defp topic(release_id), do: "renames:#{release_id}"

  @doc false
  def update!(%Rename{} = rename, changes) do
    rename = rename |> Ecto.Changeset.change(changes) |> Repo.update!()
    broadcast(rename)
    rename
  end

  def update!(%RenameFile{} = file, changes),
    do: file |> Ecto.Changeset.change(changes) |> Repo.update!()
end
