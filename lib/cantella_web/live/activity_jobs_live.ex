defmodule CantellaWeb.ActivityJobsLive do
  @moduledoc """
  Activity & Jobs (#147): what's in progress, every job with its state,
  and one job's attempts and errors in a side panel. Editors can retry,
  cancel and run jobs now.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents, only: [pagination: 1, page_param: 1]

  alias Cantella.{Activity, Authorization}
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @reload_ms 500

  @state_names %{
    "running" => "Running",
    "queued" => "Queued",
    "retrying" => "Retrying",
    "failed" => "Failed",
    "done" => "Done",
    "cancelled" => "Cancelled"
  }

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Activity.subscribe()
    scope = socket.assigns.current_scope

    {:ok,
     assign(socket,
       page_title: "Activity & Jobs",
       can_act?: Authorization.can?(scope, :retry_jobs),
       reload?: false
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters = %{"state" => blank(params["state"]), "kind" => blank(params["kind"])}

    # Opening the failures counts as having seen them, for the drawer.
    if filters["state"] == "failed" and connected?(socket),
      do: Activity.see_failures(socket.assigns.current_scope)

    {:noreply,
     socket
     |> assign(filters: filters, page: page_param(params), job_id: params["job"])
     |> load()}
  end

  defp blank(""), do: nil
  defp blank(value), do: value

  defp load(socket) do
    %{current_scope: scope, filters: filters, page: page, job_id: job_id} = socket.assigns
    {:ok, lines} = Activity.in_progress(scope)
    {:ok, kinds} = Activity.kinds(scope)
    {:ok, result} = Activity.jobs(scope, filters, page)

    job =
      with id when is_binary(id) <- job_id,
           {id, ""} <- Integer.parse(id),
           {:ok, job} <- Activity.get_job(scope, id) do
        job
      else
        _ -> nil
      end

    assign(socket, lines: lines, kinds: kinds, job: job, result: result)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Activity & Jobs
        <:subtitle>What Cantella is doing in the background, and what it did this week.</:subtitle>
      </.header>

      <section id="in-progress" class="space-y-1">
        <h2 class="text-sm font-semibold">In progress</h2>
        <p :if={@lines == []} class="text-sm text-base-content/60">Nothing running.</p>
        <ul :if={@lines != []} class="divide-y divide-base-200 rounded-box border border-base-300">
          <li
            :for={line <- @lines}
            id={"in-progress-#{line.id}"}
            class="flex items-center gap-3 px-4 py-2 text-sm"
          >
            <.link
              patch={jobs_path(%{@filters | "kind" => line.kind}, nil)}
              class="w-72 truncate font-medium hover:underline"
            >
              {line.title}
            </.link>
            <progress
              :if={!line.total and line.running}
              class="progress progress-primary flex-1"
            />
            <progress
              :if={line.total || !line.running}
              class="progress progress-primary flex-1"
              value={line.done || 0}
              max={max(line.total || 1, 1)}
            />
            <span class="w-40 text-right text-xs tabular-nums text-base-content/70">
              {progress_text(line)}
              <span :if={line.failed > 0} class="text-error">· {line.failed} failed</span>
            </span>
            <.button
              :if={@can_act?}
              id={"cancel-kind-#{line.id}"}
              phx-click="cancel-kind"
              phx-value-kind={line.kind}
              data-confirm={"Cancel every unfinished “#{line.title}” job?"}
              class="btn btn-ghost btn-xs"
            >
              Cancel all
            </.button>
          </li>
        </ul>
      </section>

      <form id="job-filters" phx-change="filter" class="flex flex-wrap items-center gap-2 text-sm">
        <select name="state" class="select select-sm w-40" aria-label="State">
          <option value="">Any state</option>
          <option
            :for={state <- Activity.states()}
            value={state}
            selected={@filters["state"] == state}
          >
            {state_name(state)}
          </option>
        </select>
        <select name="kind" class="select select-sm w-72" aria-label="Kind of work">
          <option value="">Any kind of work</option>
          <option :for={{kind, title} <- @kinds} value={kind} selected={@filters["kind"] == kind}>
            {title}
          </option>
        </select>
        <span class="text-base-content/60">{ngettext("1 job", "%{count} jobs", @result.total)}</span>
        <.button
          :if={@can_act? and @filters["state"] == "failed" and @result.total > 0}
          id="retry-all"
          phx-click="retry-all"
          class="btn btn-sm ml-auto"
        >
          Retry all
        </.button>
      </form>

      <p :if={@result.jobs == []} id="jobs-empty" class="text-sm text-base-content/60">
        No jobs match.
      </p>

      <ul
        :if={@result.jobs != []}
        id="jobs"
        class="divide-y divide-base-300 rounded-box border border-base-300"
      >
        <li
          :for={job <- @result.jobs}
          id={"job-#{job.id}"}
          data-state={job.state}
          class={[
            "flex flex-wrap items-center gap-x-3 gap-y-1 px-4 py-2 text-sm",
            @job && @job.id == job.id && "bg-base-200"
          ]}
        >
          <.link
            patch={jobs_path(@filters, @page, job.id)}
            class="min-w-0 flex-1 truncate font-medium hover:underline"
          >
            {job.label}
          </.link>
          <.link :if={job.link} navigate={job.link} class="text-xs link">Open</.link>
          <.state state={job.state} />
          <span class="w-40 text-xs text-base-content/60">{Format.datetime(job.started_at)}</span>
          <span class="w-16 text-right text-xs tabular-nums text-base-content/60">
            {took(job)}
          </span>
          <span class="w-20 text-right text-xs tabular-nums text-base-content/60">
            {job.attempt} of {job.max_attempts}
          </span>
          <p :if={job.error} class="basis-full truncate text-xs text-error">{job.error}</p>
        </li>
      </ul>

      <.pagination
        page={@result.page}
        total_pages={@result.total_pages}
        path={&jobs_path(@filters, &1)}
      />

      <aside
        :if={@job}
        id="job-detail"
        class="fixed inset-y-0 right-0 z-50 w-full max-w-lg space-y-4 overflow-y-auto border-l border-base-300 bg-base-100 p-6 shadow-xl"
      >
        <div class="flex items-start gap-3">
          <div class="min-w-0 flex-1">
            <h2 class="font-semibold">{@job.label}</h2>
            <p class="text-xs text-base-content/60">Job {@job.id} · {@job.queue} queue</p>
          </div>
          <.link
            id="job-detail-close"
            patch={jobs_path(@filters, @page)}
            aria-label="Close"
            class="btn btn-ghost btn-sm"
          >
            <.icon name="hero-x-mark" class="size-4" />
          </.link>
        </div>

        <dl class="grid grid-cols-[8rem_1fr] gap-y-1 text-sm">
          <dt class="text-base-content/60">State</dt>
          <dd><.state state={@job.state} /></dd>
          <dt class="text-base-content/60">Queued</dt>
          <dd>{Format.datetime(@job.inserted_at)}</dd>
          <dt :if={@job.started_at} class="text-base-content/60">Last started</dt>
          <dd :if={@job.started_at}>{Format.datetime(@job.started_at)}</dd>
          <dt :if={@job.finished_at} class="text-base-content/60">Finished</dt>
          <dd :if={@job.finished_at}>{Format.datetime(@job.finished_at)}</dd>
          <dt :if={@job.state in [:scheduled, :retryable]} class="text-base-content/60">
            Next run
          </dt>
          <dd :if={@job.state in [:scheduled, :retryable]} id="job-next-run">
            {Format.datetime(@job.scheduled_at)}
          </dd>
          <dt class="text-base-content/60">Attempt</dt>
          <dd>{@job.attempt} of {@job.max_attempts}</dd>
          <dt :if={@job.progress} class="text-base-content/60">Progress</dt>
          <dd :if={@job.progress}>{progress_text(@job.progress)}</dd>
        </dl>

        <p :if={@job.link}>
          <.link navigate={@job.link} class="link text-sm">Open what it's about</.link>
        </p>

        <div :if={@can_act?} class="flex gap-2">
          <.button
            :if={@job.state in [:discarded, :cancelled]}
            id="job-retry"
            phx-click="retry"
            phx-value-id={@job.id}
            class="btn btn-sm"
          >
            Retry
          </.button>
          <.button
            :if={@job.state in [:scheduled, :retryable]}
            id="job-run-now"
            phx-click="run-now"
            phx-value-id={@job.id}
            class="btn btn-sm"
          >
            Run now
          </.button>
          <.button
            :if={@job.state in [:available, :scheduled, :executing, :retryable]}
            id="job-cancel"
            phx-click="cancel"
            phx-value-id={@job.id}
            class="btn btn-sm"
          >
            Cancel
          </.button>
        </div>

        <p :if={@job.error} id="job-error" class="text-sm text-error">{@job.error}</p>

        <section :if={@job.attempts != []} id="job-attempts" class="space-y-2">
          <h3 class="text-sm font-semibold">Errors</h3>
          <div :for={attempt <- Enum.reverse(@job.attempts)} class="space-y-1 text-sm">
            <p>
              <span class="font-medium">Attempt {attempt.attempt}</span>
              <span class="text-xs text-base-content/60">· {Format.datetime(attempt.at)}</span>
            </p>
            <p class="text-error">{attempt.message}</p>
            <details :if={attempt.trace != attempt.message}>
              <summary class="cursor-pointer text-xs text-base-content/60">Technical details</summary>
              <pre class="mt-1 overflow-x-auto rounded bg-base-200 p-2 text-xs">{attempt.trace}</pre>
            </details>
          </div>
        </section>
      </aside>
    </Layouts.app>
    """
  end

  defp state_name(state), do: Map.fetch!(@state_names, state)

  attr :state, :atom, required: true

  defp state(assigns) do
    ~H"""
    <span class={["rounded px-1.5 py-0.5 text-xs", state_class(@state)]}>{state_label(@state)}</span>
    """
  end

  defp state_label(:executing), do: "Running"
  defp state_label(state) when state in [:available, :scheduled], do: "Queued"
  defp state_label(:retryable), do: "Retrying"
  defp state_label(:completed), do: "Done"
  defp state_label(:discarded), do: "Failed"
  defp state_label(:cancelled), do: "Cancelled"

  defp state_class(:executing), do: "bg-primary/15 text-primary"
  defp state_class(:completed), do: "bg-success/15 text-success"
  defp state_class(state) when state in [:discarded, :retryable], do: "bg-error/15 text-error"
  defp state_class(_), do: "bg-base-200 text-base-content/70"

  defp progress_text(%{done: nil, total: nil, running: true}), do: nil
  defp progress_text(%{done: nil, total: nil}), do: "Queued"
  defp progress_text(%{done: done, total: nil}), do: "#{Format.count(done)} found"

  defp progress_text(%{done: done, total: total}),
    do:
      "#{Format.count(done)}/#{Format.count(total)} · #{min(floor(done * 100 / max(total, 1)), 100)}%"

  defp took(%{started_at: %DateTime{} = started, finished_at: %DateTime{} = finished}) do
    seconds = DateTime.diff(finished, started)

    cond do
      seconds < 60 -> "#{seconds} s"
      seconds < 3600 -> "#{div(seconds, 60)} min"
      true -> "#{div(seconds, 3600)} h #{div(rem(seconds, 3600), 60)} min"
    end
  end

  defp took(_job), do: nil

  defp jobs_path(filters, page, job \\ nil) do
    query =
      [state: filters["state"], kind: filters["kind"], page: page != 1 && page, job: job]
      |> Enum.filter(fn {_key, value} -> value end)

    ~p"/activity?#{query}"
  end

  @impl true
  def handle_event("filter", params, socket) do
    filters = %{"state" => blank(params["state"]), "kind" => blank(params["kind"])}
    {:noreply, push_patch(socket, to: jobs_path(filters, 1))}
  end

  def handle_event("retry", %{"id" => id}, socket),
    do:
      act(
        socket,
        Activity.retry_job(socket.assigns.current_scope, String.to_integer(id)),
        "Retrying it."
      )

  def handle_event("run-now", %{"id" => id}, socket),
    do:
      act(
        socket,
        Activity.run_now(socket.assigns.current_scope, String.to_integer(id)),
        "Running it now."
      )

  def handle_event("cancel", %{"id" => id}, socket),
    do:
      act(
        socket,
        Activity.cancel_job(socket.assigns.current_scope, String.to_integer(id)),
        "Cancelled."
      )

  def handle_event("retry-all", _params, socket) do
    case Activity.retry_all(socket.assigns.current_scope, socket.assigns.filters) do
      {:ok, count} ->
        act(socket, :ok, ngettext("Retrying 1 job.", "Retrying %{count} jobs.", count))

      error ->
        act(socket, error, nil)
    end
  end

  def handle_event("cancel-kind", %{"kind" => kind}, socket) do
    case Activity.cancel_kind(socket.assigns.current_scope, kind) do
      {:ok, count} ->
        act(socket, :ok, ngettext("Cancelled 1 job.", "Cancelled %{count} jobs.", count))

      error ->
        act(socket, error, nil)
    end
  end

  defp act(socket, :ok, message), do: {:noreply, socket |> put_flash(:info, message) |> load()}

  defp act(socket, _error, _message),
    do: {:noreply, socket |> put_flash(:error, "That job can't be changed now.") |> load()}

  @impl true
  def handle_info(message, socket)
      when message == :activity_changed or (is_tuple(message) and elem(message, 0) == :progress) do
    if socket.assigns.reload? do
      {:noreply, socket}
    else
      Process.send_after(self(), :reload, @reload_ms)
      {:noreply, assign(socket, :reload?, true)}
    end
  end

  def handle_info(:reload, socket), do: {:noreply, socket |> assign(:reload?, false) |> load()}
end
