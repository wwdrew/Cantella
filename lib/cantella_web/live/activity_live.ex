defmodule CantellaWeb.ActivityLive do
  @moduledoc """
  The Activity drawer along the bottom of every page (#147): closed, how
  many jobs are in progress; open, a progress bar for each thing in
  progress. Also how many jobs failed since the User last looked. Each job, its errors and Retry are on the Activity & Jobs page.
  Rendered sticky from the app layout, so it stays across navigation.
  """
  use CantellaWeb, :live_view

  alias Cantella.Activity
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, :require_authenticated}

  # Job events can come many times a second; the drawer redraws at most this often.
  @reload_ms 300
  # How long a finished line stays, full, before it fades out. Tests wait
  # far longer, so a slow machine never drops a line mid-test.
  @linger_ms Application.compile_env(:cantella, [__MODULE__, :linger_ms], 2_000)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Activity.subscribe()

    {:ok,
     socket
     |> assign(lines: %{}, order: [], leaving: MapSet.new(), reload?: false, open?: false)
     |> load()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id="activity-drawer"
      class="fixed inset-x-0 bottom-0 z-40 border-t border-base-300 bg-base-100 shadow-lg lg:left-(--sidebar-room) lg:right-3 lg:transition-[left] lg:duration-300 lg:ease-out lg:bottom-3 lg:rounded-xl lg:border"
    >
      <div class="mx-auto max-w-5xl px-4 sm:px-6">
        <div :if={@open?} id="activity-panel" class="border-b border-base-200">
          <p :if={@order == []} class="py-2 text-sm text-muted">Nothing running.</p>
          <ul id="activity-lines" class="max-h-[40vh] divide-y divide-base-200 overflow-y-auto">
            <.line
              :for={id <- @order}
              line={@lines[id]}
              finished?={MapSet.member?(@leaving, id)}
            />
          </ul>
        </div>
        <div
          :if={@failures > 0}
          id="activity-failures"
          class="flex items-center gap-2 py-1.5 text-sm text-error"
        >
          <.icon name="hero-exclamation-triangle" class="size-4" />
          <.link navigate={~p"/activity?state=failed"} class="hover:underline">
            {ngettext("1 job failed", "%{count} jobs failed", @failures)}. See Activity & Jobs
          </.link>
          <button
            id="activity-failures-dismiss"
            type="button"
            phx-click="dismiss-failures"
            aria-label="Dismiss"
            class="btn btn-ghost btn-xs ml-auto"
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>
        <div class="flex items-center gap-2 text-sm">
          <button
            id="activity-toggle"
            type="button"
            phx-click="toggle"
            aria-expanded={to_string(@open?)}
            class="flex flex-1 items-center gap-2 py-2 hover:text-base-content"
          >
            <span :if={@unfinished > 0} class="loading loading-spinner loading-xs text-primary">
            </span>
            <.icon
              :if={@unfinished == 0}
              name="hero-check-circle"
              class="size-4 text-faint"
            />
            <span id="activity-summary" data-busy={to_string(@unfinished > 0)}>
              {summary(@unfinished)}
            </span>
            <.icon name={if @open?, do: "hero-chevron-down", else: "hero-chevron-up"} class="size-4" />
          </button>
          <.link navigate={~p"/activity"} class="text-xs text-muted hover:underline">
            Activity & Jobs
          </.link>
        </div>
      </div>
    </div>
    """
  end

  attr :line, :map, required: true
  attr :finished?, :boolean, required: true

  defp line(assigns) do
    ~H"""
    <li
      id={"activity-line-#{@line.id}"}
      data-finished={to_string(@finished?)}
      phx-remove={
        JS.hide(
          transition: {"transition-opacity duration-500", "opacity-100", "opacity-0"},
          time: 500
        )
      }
      class="flex items-center gap-3 py-1.5 text-sm"
    >
      <.link
        navigate={~p"/activity?kind=#{@line.kind}"}
        class="w-56 truncate font-medium hover:underline sm:w-72"
        title={@line.title}
      >
        {@line.title}
      </.link>
      <progress :if={bar(@line, @finished?) == :moving} class="progress progress-primary flex-1" />
      <progress
        :if={bar(@line, @finished?) != :moving}
        class={["progress flex-1", if(@finished?, do: "progress-success", else: "progress-primary")]}
        value={elem(bar(@line, @finished?), 0)}
        max={elem(bar(@line, @finished?), 1)}
      />
      <span class="w-40 text-right text-xs tabular-nums text-subtle">
        {count_text(@line, @finished?)}
        <span :if={@line.failed > 0} class="text-error">· {@line.failed} failed</span>
      </span>
    </li>
    """
  end

  defp summary(0), do: "Nothing running"
  defp summary(n), do: ngettext("1 job in progress", "%{count} jobs in progress", n)

  defp bar(_line, true), do: {1, 1}
  defp bar(%{total: total, done: done}, _) when is_integer(total), do: {done, max(total, 1)}
  defp bar(%{running: true}, _), do: :moving
  defp bar(_line, _), do: {0, 1}

  defp count_text(%{total: nil, done: nil}, true), do: "Done"
  defp count_text(%{total: nil, done: nil, running: running}, _), do: if(!running, do: "Queued")
  defp count_text(%{total: nil, done: done}, finished?), do: found(done, finished?)

  defp count_text(%{done: done, total: total}, finished?) do
    done = if finished?, do: total, else: done
    "#{Format.count(done)}/#{Format.count(total)} · #{percent(done, total)}%"
  end

  defp found(done, true), do: "#{Format.count(done)} found · Done"
  defp found(done, _), do: "#{Format.count(done)} found"

  defp percent(_done, 0), do: 100
  defp percent(done, total), do: min(floor(done * 100 / total), 100)

  @impl true
  def handle_event("toggle", _params, socket), do: {:noreply, update(socket, :open?, &(!&1))}

  def handle_event("dismiss-failures", _params, socket) do
    Activity.see_failures(socket.assigns.current_scope)
    {:noreply, assign(socket, :failures, 0)}
  end

  @impl true
  def handle_info(:activity_changed, socket), do: {:noreply, reload_soon(socket)}
  def handle_info({:progress, _id, _progress}, socket), do: {:noreply, reload_soon(socket)}

  def handle_info(:reload, socket), do: {:noreply, socket |> assign(:reload?, false) |> load()}

  def handle_info({:forget, id}, socket) do
    if MapSet.member?(socket.assigns.leaving, id) do
      {:noreply,
       assign(socket,
         lines: Map.delete(socket.assigns.lines, id),
         order: List.delete(socket.assigns.order, id),
         leaving: MapSet.delete(socket.assigns.leaving, id)
       )}
    else
      {:noreply, socket}
    end
  end

  defp reload_soon(%{assigns: %{reload?: true}} = socket), do: socket

  defp reload_soon(socket) do
    Process.send_after(self(), :reload, @reload_ms)
    assign(socket, :reload?, true)
  end

  # Lines keep their place: new ones go at the end, and one that's gone
  # stays, full, for a moment before it fades out.
  defp load(socket) do
    scope = socket.assigns.current_scope
    {:ok, current} = Activity.in_progress(scope)
    {:ok, failures} = Activity.unseen_failures(scope, current)

    %{lines: lines, order: order, leaving: leaving} = socket.assigns
    ids = MapSet.new(current, & &1.id)

    gone =
      for id <- order, not MapSet.member?(ids, id), not MapSet.member?(leaving, id), do: id

    for id <- gone, do: Process.send_after(self(), {:forget, id}, @linger_ms)

    assign(socket,
      lines: Map.merge(lines, Map.new(current, &{&1.id, &1})),
      order: order ++ for(%{id: id} <- current, id not in order, do: id),
      leaving: leaving |> MapSet.union(MapSet.new(gone)) |> MapSet.difference(ids),
      unfinished: current |> Enum.map(& &1.unfinished) |> Enum.sum(),
      failures: failures
    )
  end
end
