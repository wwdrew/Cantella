defmodule Cantella.Suggestions.Bulk do
  @moduledoc false
  # Suggested values written across many Releases at once, as one run: a job
  # per Release, so one that fails doesn't stop the rest, and each Tag Change
  # marked with the run so the whole of it can be undone.

  import Ecto.Query

  alias Cantella.{Accounts, Authorization, Repo, Suggestions}
  alias Cantella.Accounts.Scope
  alias Cantella.Suggestions.{BulkWorker, Fill}
  alias Cantella.Tagging.{Revert, TagChange}

  @queued ~w(available scheduled executing retryable suspended)

  @doc """
  Queues writing `wanted`, `%{release_id => [field]}`, taking only values
  of `kinds` (`:gap`, `:differs`). Returns the run's id.
  """
  def start(%Scope{} = scope, wanted, kinds) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         false <- map_size(wanted) == 0 && {:error, :nothing} do
      batch = Ecto.UUID.generate()

      for {release_id, fields} <- wanted do
        %{
          task: "fill",
          batch: batch,
          release_id: release_id,
          fields: Enum.map(fields, &to_string/1),
          kinds: Enum.map(kinds, &to_string/1),
          user_id: scope.user.id
        }
        |> BulkWorker.new(meta: %{label: "Fill tags"})
        |> Oban.insert!()
      end

      Cantella.Activity.broadcast_change()
      {:ok, batch}
    end
  end

  @doc """
  Undoes a run: what's still queued is dropped, and each of its Tag
  Changes is reversed, keeping anything changed since.
  """
  def undo(%Scope{} = scope, batch) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Oban.cancel_all_jobs(jobs(batch, "fill"))

      for change <- changes(batch), change.details["undone"] != true do
        %{task: "undo", batch: batch, change_id: change.id, user_id: scope.user.id}
        |> BulkWorker.new(meta: %{label: "Undo fill"})
        |> Oban.insert!()
      end

      Cantella.Activity.broadcast_change()
      :ok
    end
  end

  @doc "Recent runs, newest first, with how far each has got."
  def runs(limit \\ 5) do
    queued =
      Repo.all(
        from j in Oban.Job,
          where: j.worker == ^inspect(BulkWorker) and j.state in @queued,
          group_by: [fragment("?->>'batch'", j.args), fragment("?->>'task'", j.args)],
          select:
            {fragment("?->>'batch'", j.args), fragment("?->>'task'", j.args), count(j.id),
             min(j.inserted_at)}
      )

    changes =
      Repo.all(
        from c in TagChange,
          where: c.kind == :release_edit and fragment("? \\? 'batch'", c.details),
          order_by: c.inserted_at
      )
      |> Enum.group_by(& &1.details["batch"])

    batches = Enum.uniq(Map.keys(changes) ++ Enum.map(queued, &elem(&1, 0)))

    batches
    |> Enum.map(fn batch ->
      own = Map.get(changes, batch, [])
      mine = Enum.filter(queued, &(elem(&1, 0) == batch))
      count = fn task -> Enum.sum(for {_, ^task, n, _} <- mine, do: n) end

      %{
        batch: batch,
        at:
          case own do
            [first | _] -> first.inserted_at
            [] -> mine |> hd() |> elem(3)
          end,
        queued: count.("fill"),
        undoing: count.("undo"),
        albums: length(own),
        writing: Enum.count(own, &(&1.status != :completed)),
        undone: Enum.count(own, &(&1.details["undone"] == true)),
        fields:
          own
          |> Enum.flat_map(&Map.keys(&1.details["accepted"] || %{}))
          |> Enum.uniq()
          |> Enum.sort()
      }
    end)
    |> Enum.sort_by(& &1.at, {:desc, DateTime})
    |> Enum.take(limit)
  end

  @doc false
  def perform(%{"task" => "fill"} = args) do
    fields = Suggestions.fields() ++ Suggestions.track_fields() ++ [:track_ids]
    fields = Enum.filter(fields, &(to_string(&1) in args["fields"]))
    kinds = Enum.filter([:gap, :differs], &(to_string(&1) in args["kinds"]))

    {:ok, _count} =
      Fill.fill(scope(args), %{args["release_id"] => fields},
        kinds: kinds,
        details: %{"batch" => args["batch"]}
      )

    :ok
  end

  def perform(%{"task" => "undo", "change_id" => id} = args) do
    scope = scope(args)

    with %TagChange{} = change <- Repo.get(TagChange, id),
         {:ok, plan} <- Revert.plan(scope, {:change, id}, {:undo, id}) do
      if plan.files != [] or plan.unwritable != [] or plan.discard != [],
        do: {:ok, _} = Revert.create(scope, {:change, id}, plan)

      change
      |> Ecto.Changeset.change(details: Map.put(change.details, "undone", true))
      |> Repo.update!()

      Cantella.Activity.broadcast_change()
    end

    :ok
  end

  defp scope(%{"user_id" => id}), do: id |> Accounts.get_user!() |> Scope.for_user()

  defp jobs(batch, task) do
    from j in Oban.Job,
      where:
        j.worker == ^inspect(BulkWorker) and fragment("?->>'batch' = ?", j.args, ^batch) and
          fragment("?->>'task' = ?", j.args, ^task)
  end

  defp changes(batch) do
    Repo.all(
      from c in TagChange,
        where: c.kind == :release_edit and fragment("?->>'batch' = ?", c.details, ^batch),
        order_by: [desc: c.inserted_at]
    )
  end
end
