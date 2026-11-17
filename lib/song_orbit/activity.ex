defmodule SongOrbit.Activity do
  @moduledoc """
  Background jobs as Users see them: what's running, what finished and what
  failed.

  Backed by Oban's own job table. Workers give their jobs a human `label`
  when enqueuing, and may report `progress` and a friendly `error` through
  this module; all three live in the job's meta.
  """

  import Ecto.Query

  alias SongOrbit.{Authorization, Repo}
  alias SongOrbit.Accounts.Scope

  @pubsub SongOrbit.PubSub
  @topic "activity"
  @active ~w(available scheduled executing retryable)
  @finished ~w(completed discarded cancelled)
  @progress_interval_ms 250

  @type entry :: %{
          id: integer(),
          label: String.t(),
          state: atom(),
          progress: %{done: non_neg_integer(), total: non_neg_integer() | nil} | nil,
          error: String.t() | nil,
          finished_at: DateTime.t() | nil
        }

  @doc "Subscribes the caller to `:activity_changed` and `{:progress, job_id, progress}`."
  def subscribe, do: Phoenix.PubSub.subscribe(@pubsub, @topic)

  def broadcast_change, do: Phoenix.PubSub.broadcast(@pubsub, @topic, :activity_changed)

  @doc "Unfinished jobs, oldest first, and the most recently finished ones."
  def list_jobs(%Scope{} = scope, recent_limit \\ 10) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      active = Repo.all(from j in Oban.Job, where: j.state in @active, order_by: j.id)

      recent =
        Repo.all(
          from j in Oban.Job,
            where: j.state in @finished,
            order_by: [
              desc: fragment("coalesce(?, ?, ?)", j.completed_at, j.discarded_at, j.cancelled_at)
            ],
            limit: ^recent_limit
        )

      {:ok, %{active: Enum.map(active, &entry/1), recent: Enum.map(recent, &entry/1)}}
    end
  end

  @doc """
  Records a running job's progress. `total` may be nil while it's unknown.
  Throttled, so it's cheap to call for every item.
  """
  def report_progress(%Oban.Job{id: id}, done, total) do
    key = {__MODULE__, :progress_at, id}
    now = System.monotonic_time(:millisecond)
    last = Process.get(key)

    if is_nil(last) or now - last >= @progress_interval_ms or done == total do
      Process.put(key, now)
      progress = %{"done" => done, "total" => total}
      put_meta(id, %{"progress" => progress})
      Phoenix.PubSub.broadcast(@pubsub, @topic, {:progress, id, to_progress(progress)})
    end

    :ok
  end

  @doc "Records why a job failed, in words a User can act on. Returns `{:error, message}`."
  def fail(%Oban.Job{id: id}, message) do
    put_meta(id, %{"error" => message})
    {:error, message}
  end

  @doc "Runs a failed or cancelled job again."
  def retry_job(%Scope{} = scope, id) do
    with :ok <- Authorization.authorize(scope, :retry_jobs),
         %Oban.Job{state: state} = job when state in ["discarded", "cancelled"] <-
           Repo.get(Oban.Job, id) || {:error, :not_found} do
      put_meta(job.id, %{"error" => nil, "progress" => nil})
      :ok = Oban.retry_job(job.id)
      broadcast_change()
    else
      %Oban.Job{} -> {:error, :not_retryable}
      error -> error
    end
  end

  @doc """
  Fails jobs left executing by a previous run of the app, so they can be
  retried and don't block new ones. Assumes a single node.
  """
  def recover_interrupted(started_before) do
    error = %{"error" => "Interrupted because SongOrbit restarted"}

    {count, _} =
      Repo.update_all(
        from(j in Oban.Job,
          where: j.state == "executing" and j.attempted_at < ^started_before,
          update: [
            set: [
              state: "discarded",
              discarded_at: ^DateTime.utc_now(),
              meta: fragment("? || ?", j.meta, ^error)
            ]
          ]
        ),
        []
      )

    count
  end

  defp put_meta(id, changes) do
    Repo.update_all(
      from(j in Oban.Job,
        where: j.id == ^id,
        update: [set: [meta: fragment("? || ?", j.meta, ^changes)]]
      ),
      []
    )
  end

  defp entry(%Oban.Job{} = job) do
    %{
      id: job.id,
      label: job.meta["label"] || job.worker |> String.split(".") |> List.last(),
      # A page to follow the work on, such as a Conversion's.
      link: job.meta["link"],
      state: String.to_existing_atom(job.state),
      progress: to_progress(job.meta["progress"]),
      error: job.meta["error"] || last_error(job),
      finished_at: job.completed_at || job.discarded_at || job.cancelled_at
    }
  end

  defp to_progress(%{"done" => done, "total" => total}), do: %{done: done, total: total}
  defp to_progress(_), do: nil

  defp last_error(%Oban.Job{state: state, errors: [_ | _] = errors})
       when state in ["discarded", "retryable"] do
    errors |> List.last() |> Map.get("error", "") |> String.split("\n") |> hd()
  end

  defp last_error(_job), do: nil
end
