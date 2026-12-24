defmodule Cantella.Activity do
  @moduledoc """
  Background jobs as Users see them: what's running, what finished and what
  failed.

  Backed by Oban's own job table. Workers give their jobs a human `label`
  when enqueuing, and may report `progress` and a friendly `error` through
  this module; all three live in the job's meta.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope

  @topic "activity"
  @active ~w(available scheduled executing retryable)
  @finished ~w(completed discarded cancelled)
  @progress_interval_ms 250

  # Jobs that report their own progress get a drawer line each.
  @own_line ~w(Cantella.Library.ScanWorker Cantella.Library.InspectWorker
               Cantella.Catalogue.CatalogueWorker)

  # What each kind of work is called on its drawer line, by worker and task.
  @titles %{
    {"AcoustID", "identify"} => "Identifying tracks",
    {"AcoustID", "sweep"} => "Looking for audio to identify",
    {"Acquisition", "apply_wanted"} => "Adding wanted albums",
    {"Acquisition", "check"} => "Checking download clients",
    {"Acquisition", "import"} => "Importing downloads",
    {"Acquisition", "continue_imports"} => "Importing downloads",
    {"Acquisition", "finish_import"} => "Finishing imports",
    {"Acquisition", "refresh"} => "Following downloads",
    {"Acquisition", "rss_sync"} => "Checking indexers for new releases",
    {"Acquisition", "search_wanted"} => "Searching for wanted albums",
    {"Acquisition", "soulseek_sweep"} => "Searching Soulseek",
    {"Artwork", "check"} => "Checking artwork",
    {"Artwork", "sweep"} => "Checking artwork",
    {"Artwork", "sources"} => "Finding edition covers",
    {"Artwork", "sources_due"} => "Finding edition covers",
    {"Conversion", "copy"} => "Converting files",
    {"Conversion", "scan"} => "Looking for new Copies",
    {"Discogs", "collection"} => "Reading your Discogs collection",
    {"Discogs", "discography"} => "Reading discographies from Discogs",
    {"Discogs", "identify"} => "Checking the Discogs connection",
    {"Discogs", "link_release"} => "Linking Releases to Discogs",
    {"Discogs", "master_link"} => "Reading albums (masters) from Discogs",
    {"Discogs", "match_edition"} => "Matching editions on Discogs",
    {"Discogs", "name"} => "Naming Discogs links",
    {"Discogs", "refresh_due"} => "Refreshing discographies from Discogs",
    {"Discogs", "related"} => "Finding related artists on Discogs",
    {"Discogs", "release_details"} => "Reading releases from Discogs",
    {"Discogs", "search"} => "Searching Discogs for Artists",
    {"Discogs", "sweep"} => "Looking for new Discogs links",
    {"Discogs", "versions"} => "Reading versions from Discogs",
    {"MusicBrainz", "collaborations"} => "Splitting collaboration credits",
    {"MusicBrainz", "cross_link"} => "Cross-linking Artists",
    {"MusicBrainz", "discography"} => "Reading discographies from MusicBrainz",
    {"MusicBrainz", "related"} => "Finding related artists on MusicBrainz",
    {"MusicBrainz", "link_release"} => "Linking Releases to MusicBrainz",
    {"MusicBrainz", "match_edition"} => "Matching editions on MusicBrainz",
    {"MusicBrainz", "review_edition"} => "Looking for better matches on MusicBrainz",
    {"MusicBrainz", "refresh_due"} => "Refreshing discographies from MusicBrainz",
    {"MusicBrainz", "release_details"} => "Reading releases from MusicBrainz",
    {"MusicBrainz", "sweep"} => "Looking for new MusicBrainz links",
    {"MusicBrainz", "versions"} => "Reading releases from MusicBrainz",
    {"ReplayGain", "measure"} => "Measuring ReplayGain",
    {"ReplayGain", "sweep"} => "Looking for audio to measure",
    {"ReplayGain", "refresh"} => "Looking for audio to measure",
    {"RipLogs", "check"} => "Reading rip logs",
    {"RipLogs", "sweep"} => "Reading rip logs",
    {"RipLogs", "audit"} => "Checking rip logs",
    {"RipLogs", "lookup"} => "Looking up rips in the rip databases",
    {"Library.Scan", nil} => "Scanning",
    {"Library.Inspect", nil} => "Reading file details",
    {"Catalogue.Catalogue", nil} => "Updating the catalogue",
    {"RipLogs.Verify", nil} => "Verifying rips",
    {"Renaming.Rename", nil} => "Renaming files",
    {"Tagging.TagWrite", nil} => "Writing tags",
    {"Library.RescanScheduler", nil} => "Checking Storage Roots for changes",
    {"Policies", nil} => "Applying your policies"
  }

  @type entry :: %{
          id: integer(),
          label: String.t(),
          state: atom(),
          progress: %{done: non_neg_integer(), total: non_neg_integer() | nil} | nil,
          error: String.t() | nil,
          finished_at: DateTime.t() | nil
        }

  @doc "Subscribes the caller to `:activity_changed` and `{:progress, job_id, progress}`."
  def subscribe, do: Cantella.Events.subscribe(@topic)

  def broadcast_change, do: Cantella.Events.broadcast(@topic, :activity_changed)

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

  @type line :: %{
          id: String.t(),
          kind: String.t(),
          title: String.t(),
          done: non_neg_integer() | nil,
          total: non_neg_integer() | nil,
          failed: non_neg_integer(),
          running: boolean(),
          unfinished: pos_integer()
        }

  @doc """
  What the Activity drawer shows (#147): one line per thing in progress.

  A job that reports its own progress, such as a scan, has a line of its
  own counting its items. Other jobs share a line per kind of work, which
  counts every job of that kind finished since the line appeared, failed
  ones included. `done` and `total` are nil while there's nothing to count.
  Jobs started by a timer are left out; the work they start isn't.
  """
  @spec in_progress(Scope.t()) :: {:ok, [line()]} | {:error, :unauthorized}
  def in_progress(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      base = from(j in Oban.Job, where: j.state in @active) |> without_timers()

      # Counted by the database: a queue can hold many thousands of jobs, and
      # this runs for every page and every change.
      own =
        base
        |> where([j], j.worker in @own_line)
        |> order_by([j], j.id)
        |> Repo.all()
        |> Enum.map(&line({:job, &1.id}, [&1]))

      groups =
        base
        |> where([j], j.worker not in @own_line)
        |> group_by([j], [j.worker, fragment("?->>'task'", j.args)])
        |> select([j], %{
          worker: j.worker,
          task: fragment("?->>'task'", j.args),
          count: count(j.id),
          since: min(j.inserted_at),
          first_id: min(j.id),
          running: fragment("bool_or(? = 'executing')", j.state)
        })
        |> Repo.all()

      firsts =
        Repo.all(from j in Oban.Job, where: j.id in ^Enum.map(groups, & &1.first_id))
        |> Map.new(&{&1.id, &1})

      shared =
        Enum.map(groups, fn group ->
          line({:work, group.worker, group.task}, %{group | first_id: firsts[group.first_id]})
        end)

      lines =
        (own ++ shared)
        |> Enum.sort_by(& &1.first)
        |> Enum.map(&Map.delete(&1, :first))

      {:ok, lines}
    end
  end

  @doc """
  How many jobs failed since the User last looked, leaving out those still
  shown on a line in progress.
  """
  def unseen_failures(%Scope{user: user} = scope, lines) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      seen =
        Repo.one(
          from u in Cantella.Accounts.User,
            where: u.id == ^user.id,
            select: u.job_failures_seen_at
        )

      on_lines = MapSet.new(lines, & &1.id)

      query = from j in Oban.Job, where: j.state == "discarded"
      query = if seen, do: where(query, [j], j.discarded_at > ^seen), else: query

      count =
        query
        |> group_by([j], [j.worker, fragment("?->>'task'", j.args)])
        |> select([j], {j.worker, fragment("?->>'task'", j.args), count(j.id)})
        |> Repo.all()
        |> Enum.reject(fn {worker, task, _} ->
          worker not in @own_line and line_id({:work, worker, task}) in on_lines
        end)
        |> Enum.map(&elem(&1, 2))
        |> Enum.sum()

      {:ok, count}
    end
  end

  @doc "Marks the User's failed jobs as seen, so the drawer stops counting them."
  def see_failures(%Scope{user: user}) do
    Repo.update_all(from(u in Cantella.Accounts.User, where: u.id == ^user.id),
      set: [job_failures_seen_at: DateTime.utc_now()]
    )

    broadcast_change()
  end

  defp without_timers(query),
    do: where(query, [j], not fragment("coalesce((?->>'cron')::boolean, false)", j.meta))

  defp work(%Oban.Job{worker: worker, args: args}), do: {:work, worker, args["task"]}

  defp title(worker, task, job), do: Map.get(@titles, {short(worker), task}) || label(job)

  defp line_id({:job, id}), do: "job-#{id}"

  defp line_id({:work, worker, task}) do
    [short(worker), task]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("-")
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
  end

  defp short(worker),
    do:
      worker
      |> String.replace_prefix("Cantella.", "")
      |> String.replace_suffix("Worker", "")
      |> String.trim_trailing(".")

  defp line({:job, _} = kind, [job]) do
    {done, total} =
      case to_progress(job.meta["progress"]) do
        %{done: done, total: total} -> {done, total}
        nil -> {nil, nil}
      end

    %{
      id: line_id(kind),
      kind: line_id(work(job)),
      title: label(job),
      done: done,
      total: total,
      failed: 0,
      running: job.state == "executing",
      unfinished: 1,
      first: job.id
    }
  end

  defp line({:work, worker, task} = kind, %{first_id: first} = group) do
    %{done: done, failed: failed} =
      from(j in Oban.Job,
        where:
          j.worker == ^worker and j.state in @finished and
            fragment("coalesce(?, ?, ?)", j.completed_at, j.discarded_at, j.cancelled_at) >=
              ^group.since,
        select: %{done: count(j.id), failed: filter(count(j.id), j.state == "discarded")}
      )
      |> where_task(task)
      |> without_timers()
      |> Repo.one()

    {done, total} =
      case {done, group.count} do
        # A lone job counts its own items, or has nothing to count.
        {0, 1} ->
          case to_progress(first.meta["progress"]) do
            %{done: done, total: total} -> {done, total}
            nil -> {nil, nil}
          end

        _ ->
          {done, done + group.count}
      end

    %{
      id: line_id(kind),
      kind: line_id(kind),
      title: title(worker, task, first),
      done: done,
      total: total,
      failed: failed,
      running: group.running,
      unfinished: group.count,
      first: first.id
    }
  end

  defp where_task(query, nil), do: where(query, [j], is_nil(fragment("?->>'task'", j.args)))
  defp where_task(query, task), do: where(query, [j], fragment("?->>'task'", j.args) == ^task)

  # Its own label, else what the kind of work is called, else the module name.
  defp label(job),
    do:
      job.meta["label"] || Map.get(@titles, {short(job.worker), job.args["task"]}) ||
        job.worker |> String.split(".") |> List.last()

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
      Cantella.Events.broadcast(@topic, {:progress, id, to_progress(progress)})
    end

    :ok
  end

  @doc "Records why a job failed, in words a User can act on. Returns `{:error, message}`."
  def fail(%Oban.Job{id: id}, message) do
    put_meta(id, %{"error" => message})
    {:error, message}
  end

  @states %{
    "running" => ~w(executing),
    "queued" => ~w(available scheduled),
    "retrying" => ~w(retryable),
    "failed" => ~w(discarded),
    "done" => ~w(completed),
    "cancelled" => ~w(cancelled)
  }
  @per_page 50

  @doc "The state filters on the Activity & Jobs page, in order."
  def states, do: ~w(running queued retrying failed done cancelled)

  @doc """
  Every kind of work with a job on record, for the page's filter:
  `{kind, title}`, by title.
  """
  def kinds(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      kinds =
        from(j in Oban.Job,
          group_by: [j.worker, fragment("?->>'task'", j.args)],
          select: {j.worker, fragment("?->>'task'", j.args), fragment("min(?->>'label')", j.meta)}
        )
        |> Repo.all()
        |> Enum.map(fn {worker, task, label} ->
          {line_id({:work, worker, task}),
           title(worker, task, %Oban.Job{worker: worker, meta: %{"label" => label}})}
        end)
        |> Enum.uniq_by(&elem(&1, 0))
        |> Enum.sort_by(&elem(&1, 1))

      {:ok, kinds}
    end
  end

  @doc """
  One page of jobs for the Activity & Jobs page, newest first, filtered by
  `"state"` (see `states/0`) and `"kind"` (a line's `kind`).
  """
  def jobs(%Scope{} = scope, filters, page \\ 1) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      query = filtered(filters)
      total = Repo.aggregate(query, :count)

      jobs =
        Repo.all(
          from j in query,
            order_by: [desc: j.id],
            limit: @per_page,
            offset: ^((max(page, 1) - 1) * @per_page)
        )

      {:ok,
       %{
         jobs: Enum.map(jobs, &entry/1),
         total: total,
         page: max(page, 1),
         total_pages: max(ceil(total / @per_page), 1)
       }}
    end
  end

  @doc "One job with every attempt's error, for the page's side panel."
  def get_job(%Scope{} = scope, id) do
    with :ok <- Authorization.authorize(scope, :view_library),
         %Oban.Job{} = job <- Repo.get(Oban.Job, id) || {:error, :not_found} do
      attempts =
        Enum.map(job.errors, fn error ->
          {:ok, at, _} = DateTime.from_iso8601(error["at"])

          %{
            attempt: error["attempt"],
            at: at,
            message: error["error"] |> to_string() |> String.split("\n") |> hd(),
            trace: error["error"]
          }
        end)

      {:ok,
       Map.merge(entry(job), %{
         queue: job.queue,
         worker: job.worker,
         args: job.args,
         scheduled_at: job.scheduled_at,
         inserted_at: job.inserted_at,
         attempts: attempts
       })}
    end
  end

  defp filtered(filters) do
    query = from(j in Oban.Job)

    query =
      case @states[filters["state"]] do
        nil -> query
        states -> where(query, [j], j.state in ^states)
      end

    case filters["kind"] do
      kind when kind in [nil, ""] ->
        query

      kind ->
        pairs =
          from(j in Oban.Job, distinct: true, select: {j.worker, fragment("?->>'task'", j.args)})
          |> Repo.all()
          |> Enum.filter(&(line_id({:work, elem(&1, 0), elem(&1, 1)}) == kind))

        matches =
          Enum.reduce(pairs, dynamic(false), fn {worker, task}, acc ->
            task_match =
              if task,
                do: dynamic([j], fragment("?->>'task'", j.args) == ^task),
                else: dynamic([j], is_nil(fragment("?->>'task'", j.args)))

            dynamic([j], ^acc or (j.worker == ^worker and ^task_match))
          end)

        where(query, ^matches)
    end
  end

  @doc "Runs every failed job the filters show again. Returns how many."
  def retry_all(%Scope{} = scope, filters) do
    with :ok <- Authorization.authorize(scope, :retry_jobs) do
      query = from j in filtered(filters), where: j.state == "discarded"
      ids = Repo.all(from j in query, select: j.id)
      for id <- ids, do: put_meta(id, %{"error" => nil, "progress" => nil})
      {:ok, count} = Oban.retry_all_jobs(from(j in Oban.Job, where: j.id in ^ids))
      broadcast_change()
      {:ok, count}
    end
  end

  @doc "Cancels a queued or running job. It's kept, and can be retried."
  def cancel_job(%Scope{} = scope, id) do
    with :ok <- Authorization.authorize(scope, :retry_jobs),
         %Oban.Job{state: state} = job when state in @active <-
           Repo.get(Oban.Job, id) || {:error, :not_found} do
      :ok = Oban.cancel_job(job.id)
      broadcast_change()
    else
      %Oban.Job{} -> {:error, :not_cancellable}
      error -> error
    end
  end

  @doc "Cancels every unfinished job of a kind of work. Returns how many."
  def cancel_kind(%Scope{} = scope, kind) do
    with :ok <- Authorization.authorize(scope, :retry_jobs) do
      {:ok, count} =
        Oban.cancel_all_jobs(from j in filtered(%{"kind" => kind}), where: j.state in @active)

      broadcast_change()
      {:ok, count}
    end
  end

  @doc "Runs a job that's waiting to retry, or scheduled for later, straight away."
  def run_now(%Scope{} = scope, id) do
    with :ok <- Authorization.authorize(scope, :retry_jobs),
         %Oban.Job{state: state} = job when state in ~w(scheduled retryable) <-
           Repo.get(Oban.Job, id) || {:error, :not_found} do
      :ok = Oban.retry_job(job.id)
      broadcast_change()
    else
      %Oban.Job{} -> {:error, :not_waiting}
      error -> error
    end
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
    error = %{"error" => "Interrupted because Cantella restarted"}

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
      label: label(job),
      # A page to follow the work on, such as a Conversion's.
      link: job.meta["link"] || subject_link(job.args),
      kind: line_id(work(job)),
      attempt: job.attempt,
      max_attempts: job.max_attempts,
      started_at: job.attempted_at,
      state: String.to_existing_atom(job.state),
      progress: to_progress(job.meta["progress"]),
      error: job.meta["error"] || last_error(job),
      finished_at: job.completed_at || job.discarded_at || job.cancelled_at
    }
  end

  # What a job is about, from the ids its arguments name.
  defp subject_link(%{"release_id" => id}) when is_binary(id), do: "/releases/#{id}"
  defp subject_link(%{"artist_id" => id}) when is_binary(id), do: "/artists/#{id}"
  defp subject_link(%{"download_id" => id}) when is_binary(id), do: "/downloads/#{id}"
  defp subject_link(_args), do: nil

  defp to_progress(%{"done" => done, "total" => total}), do: %{done: done, total: total}
  defp to_progress(_), do: nil

  defp last_error(%Oban.Job{state: state, errors: [_ | _] = errors})
       when state in ["discarded", "retryable"] do
    errors |> List.last() |> Map.get("error", "") |> String.split("\n") |> hd()
  end

  defp last_error(_job), do: nil
end
