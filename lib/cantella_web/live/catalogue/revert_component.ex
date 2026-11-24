defmodule CantellaWeb.Catalogue.RevertComponent do
  @moduledoc """
  Undo and Revert for an Audio File, a Release or an Artist (ADR-0009),
  in place on its page (#169): their tag history with "Undo just this" and
  "Back to before this", plus "Undo the last change" and "Back to how it
  was found". Every option is previewed before anything is written. Opened
  with `undo` (a change's id) it goes straight to that preview. Tells its
  page when it's done with `{:revert_closed, :written | :cancelled, message}`.
  """
  use CantellaWeb, :live_component

  import CantellaWeb.TaggingComponents, only: [tag_preview: 1]

  alias Cantella.Tagging.Revert
  alias CantellaWeb.Format

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    if socket.assigns[:opened] == {assigns.ref, assigns[:undo]} do
      {:ok, socket}
    else
      {:ok, history} = Revert.history(assigns.scope, assigns.ref)

      socket =
        assign(socket,
          history: history,
          plan: nil,
          opened: {assigns.ref, assigns[:undo]}
        )

      {:ok, if(assigns[:undo], do: plan(socket, {:undo, assigns.undo}), else: socket)}
    end
  end

  @impl true
  def handle_event("plan", %{"mode" => "last"}, socket), do: {:noreply, plan(socket, :last)}

  def handle_event("plan", %{"mode" => "baseline"}, socket),
    do: {:noreply, plan(socket, :baseline)}

  def handle_event("plan", %{"mode" => "undo", "change" => id}, socket),
    do: {:noreply, plan(socket, {:undo, id})}

  def handle_event("plan", %{"mode" => "before", "change" => id}, socket),
    do: {:noreply, plan(socket, {:before, id})}

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, :plan, nil)}

  def handle_event("cancel", _params, socket) do
    send(self(), {:revert_closed, :cancelled, nil})
    {:noreply, socket}
  end

  def handle_event("write", _params, socket) do
    %{scope: scope, ref: ref, plan: plan} = socket.assigns
    {:ok, _change} = Revert.create(scope, ref, plan)

    send(
      self(),
      {:revert_closed, :written, "#{plan.summary}: writing #{length(plan.files)} files."}
    )

    {:noreply, socket}
  end

  defp plan(socket, mode) do
    case Revert.plan(socket.assigns.scope, socket.assigns.ref, mode) do
      {:ok, plan} ->
        assign(socket, :plan, plan)

      {:error, :nothing_to_undo} ->
        send(self(), {:revert_flash, :error, "There's nothing to undo yet."})
        socket
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id="revert-panel" class="panel animate-rise space-y-4">
      <div class="flex items-center justify-between gap-2">
        <h2 class="font-semibold">Revert tags</h2>
        <button
          id="close-revert"
          type="button"
          phx-click="cancel"
          phx-target={@myself}
          class="btn btn-ghost btn-xs btn-square"
          aria-label="Close"
        >
          <.icon name="hero-x-mark" class="size-4" />
        </button>
      </div>

      <div :if={!@plan} class="space-y-4">
        <p class="text-sm text-muted">
          Undoing puts back only the fields a change set, and keeps anything edited since. Going back
          to how it was found restores every file exactly.
        </p>
        <div class="flex flex-wrap gap-2">
          <button
            :if={@history != []}
            id="undo-last"
            phx-click="plan"
            phx-target={@myself}
            phx-value-mode="last"
            class="btn btn-sm"
          >
            <.icon name="hero-arrow-uturn-left" class="size-4" /> Undo the last change
          </button>
          <button
            id="back-to-found"
            phx-click="plan"
            phx-target={@myself}
            phx-value-mode="baseline"
            class="btn btn-sm"
          >
            <.icon name="hero-clock" class="size-4" /> Back to how it was found
          </button>
        </div>

        <div>
          <h3 class="mb-2 text-sm font-semibold text-subtle">Tag history</h3>
          <p :if={@history == []} class="text-sm text-muted">
            Cantella hasn't changed these tags yet.
          </p>
          <ol :if={@history != []} id="tag-history" class="row-list">
            <li
              :for={change <- @history}
              id={"change-#{change.id}"}
              class="flex flex-wrap items-center gap-3 px-4 py-2 text-sm"
            >
              <div class="min-w-0 flex-1">
                <p class="font-medium">{change.summary}</p>
                <p class="text-xs text-muted">
                  {Format.datetime(change.inserted_at)}
                  <span :if={change.user}>· {change.user.username}</span> · {counts(change)}
                </p>
              </div>
              <button
                id={"undo-#{change.id}"}
                phx-click="plan"
                phx-target={@myself}
                phx-value-mode="undo"
                phx-value-change={change.id}
                class="btn btn-xs"
              >
                Undo just this
              </button>
              <button
                id={"before-#{change.id}"}
                phx-click="plan"
                phx-target={@myself}
                phx-value-mode="before"
                phx-value-change={change.id}
                class="btn btn-xs btn-ghost"
              >
                Back to before this
              </button>
            </li>
          </ol>
        </div>
      </div>

      <div :if={@plan}>
        <h3 id="revert-summary" class="mb-3 font-semibold">{@plan.summary}</h3>
        <.tag_preview plan={@plan} target={@myself} />
      </div>
    </section>
    """
  end

  defp counts(change) do
    change.files
    |> Enum.frequencies_by(& &1.status)
    |> Enum.map_join(", ", fn {status, n} -> "#{n} #{status}" end)
  end
end
