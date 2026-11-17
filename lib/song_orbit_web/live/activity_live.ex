defmodule SongOrbitWeb.ActivityLive do
  @moduledoc """
  The Activity drawer: background jobs, live, along the bottom of every page.
  Rendered sticky from the app layout, so it stays open across navigation.
  """
  use SongOrbitWeb, :live_view

  alias SongOrbit.{Activity, Authorization}

  on_mount {SongOrbitWeb.UserAuth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Activity.subscribe()

    {:ok,
     socket
     |> assign(:open?, false)
     |> assign(:can_retry?, Authorization.can?(socket.assigns.current_scope, :retry_jobs))
     |> load_jobs()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id="activity-drawer"
      class="fixed inset-x-0 bottom-0 z-40 border-t border-base-300 bg-base-100 shadow-lg lg:left-64"
    >
      <div
        :if={@open?}
        id="activity-panel"
        class="mx-auto max-h-80 max-w-5xl overflow-y-auto px-4 sm:px-6"
      >
        <p :if={@active == [] and @recent == []} class="py-3 text-sm text-base-content/60">
          No background jobs yet.
        </p>
        <ul class="divide-y divide-base-200">
          <.job :for={job <- @active ++ @recent} job={job} can_retry?={@can_retry?} />
        </ul>
      </div>
      <button
        id="activity-toggle"
        type="button"
        phx-click="toggle"
        aria-expanded={to_string(@open?)}
        class="mx-auto flex w-full max-w-5xl items-center gap-2 px-4 py-2 text-sm hover:bg-base-200 sm:px-6"
      >
        <span :if={@status == :busy} class="loading loading-spinner loading-xs text-primary"></span>
        <.icon :if={@status == :failed} name="hero-exclamation-triangle" class="size-4 text-error" />
        <.icon :if={@status == :idle} name="hero-check-circle" class="size-4 text-base-content/50" />
        <span id="activity-summary" data-status={@status}>{@summary}</span>
        <.icon
          name={if @open?, do: "hero-chevron-down", else: "hero-chevron-up"}
          class="ml-auto size-4"
        />
      </button>
    </div>
    """
  end

  attr :job, :map, required: true
  attr :can_retry?, :boolean, required: true

  defp job(assigns) do
    ~H"""
    <li
      id={"job-#{@job.id}"}
      data-state={@job.state}
      class="flex flex-wrap items-center gap-x-3 py-2 text-sm"
    >
      <.link :if={@job.link} navigate={@job.link} class="font-medium hover:underline">
        {@job.label}
      </.link>
      <span :if={!@job.link} class="font-medium">{@job.label}</span>
      <span class={["rounded px-1.5 py-0.5 text-xs", state_class(@job.state)]}>
        {state_label(@job.state)}
      </span>
      <span :if={@job.state == :executing && @job.progress} class="flex items-center gap-2 text-xs">
        <progress
          :if={@job.progress.total}
          class="progress progress-primary w-32"
          value={@job.progress.done}
          max={max(@job.progress.total, 1)}
        />
        <span class="tabular-nums text-base-content/70">{progress_text(@job.progress)}</span>
      </span>
      <span :if={@job.finished_at} class="text-xs text-base-content/60">
        {Calendar.strftime(@job.finished_at, "%H:%M")}
      </span>
      <.button
        :if={@can_retry? && @job.state in [:discarded, :cancelled]}
        id={"retry-job-#{@job.id}"}
        phx-click="retry"
        phx-value-id={@job.id}
        class="btn btn-xs ml-auto"
      >
        Retry
      </.button>
      <p :if={@job.error} class="basis-full text-xs text-error">{@job.error}</p>
    </li>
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

  defp progress_text(%{done: done, total: nil}), do: "#{done} found"
  defp progress_text(%{done: done, total: total}), do: "#{done} / #{total}"

  @impl true
  def handle_event("toggle", _params, socket), do: {:noreply, update(socket, :open?, &(!&1))}

  def handle_event("retry", %{"id" => id}, socket) do
    case Activity.retry_job(socket.assigns.current_scope, String.to_integer(id)) do
      :ok -> {:noreply, socket}
      {:error, _} -> {:noreply, put_flash(socket, :error, "That job can't be retried.")}
    end
  end

  @impl true
  def handle_info(:activity_changed, socket), do: {:noreply, load_jobs(socket)}

  def handle_info({:progress, id, progress}, socket) do
    active =
      Enum.map(socket.assigns.active, &if(&1.id == id, do: %{&1 | progress: progress}, else: &1))

    {:noreply, assign(socket, :active, active)}
  end

  defp load_jobs(socket) do
    {:ok, %{active: active, recent: recent}} = Activity.list_jobs(socket.assigns.current_scope)
    {status, summary} = summarise(active, recent)
    assign(socket, active: active, recent: recent, status: status, summary: summary)
  end

  defp summarise(active, recent) do
    running = Enum.count(active, &(&1.state == :executing))
    waiting = length(active) - running
    failed = Enum.count(recent, &(&1.state == :discarded))

    cond do
      active != [] ->
        {:busy,
         [running > 0 && "#{running} running", waiting > 0 && "#{waiting} queued"]
         |> Enum.filter(& &1)
         |> Enum.join(" · ")}

      failed > 0 ->
        {:failed, ngettext("1 job failed", "%{count} jobs failed", failed)}

      true ->
        {:idle, "No jobs running"}
    end
  end
end
