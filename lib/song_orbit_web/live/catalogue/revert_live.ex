defmodule SongOrbitWeb.Catalogue.RevertLive do
  @moduledoc """
  Undo and Revert for an Audio File, a Release or an Artist (ADR-0009):
  their tag history with "Undo just this" and "Back to before this", plus
  "Undo the last change" and "Back to how it was found". Every option is
  previewed before anything is written.
  """
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.TaggingComponents, only: [tag_preview: 1]

  alias SongOrbit.Tagging.Revert
  alias SongOrbitWeb.Format

  on_mount {SongOrbitWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    ref = {socket.assigns.live_action, id}
    subject = Revert.subject(ref)
    {:ok, history} = Revert.history(socket.assigns.current_scope, ref)

    {:ok,
     socket
     |> assign(:page_title, "Revert #{subject.name}")
     |> assign(ref: ref, subject: subject, history: history, plan: nil)}
  end

  @impl true
  def handle_params(%{"undo" => change_id}, _uri, socket),
    do: {:noreply, plan(socket, {:undo, change_id})}

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  @impl true
  def handle_event("plan", %{"mode" => "last"}, socket), do: {:noreply, plan(socket, :last)}

  def handle_event("plan", %{"mode" => "baseline"}, socket),
    do: {:noreply, plan(socket, :baseline)}

  def handle_event("plan", %{"mode" => "undo", "change" => id}, socket),
    do: {:noreply, plan(socket, {:undo, id})}

  def handle_event("plan", %{"mode" => "before", "change" => id}, socket),
    do: {:noreply, plan(socket, {:before, id})}

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, :plan, nil)}

  def handle_event("write", _params, socket) do
    %{current_scope: scope, ref: ref, plan: plan} = socket.assigns
    {:ok, _change} = Revert.create(scope, ref, plan)

    {:noreply,
     socket
     |> put_flash(:info, "#{plan.summary}: writing #{length(plan.files)} files.")
     |> push_navigate(to: back_path(ref))}
  end

  defp plan(socket, mode) do
    case Revert.plan(socket.assigns.current_scope, socket.assigns.ref, mode) do
      {:ok, plan} -> assign(socket, :plan, plan)
      {:error, :nothing_to_undo} -> put_flash(socket, :error, "There's nothing to undo yet.")
    end
  end

  defp back_path({:release, id}), do: ~p"/releases/#{id}"
  defp back_path({:artist, id}), do: ~p"/artists/#{id}"
  defp back_path({:file, id}), do: ~p"/library/files/#{id}"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.link navigate={back_path(@ref)} class="text-sm text-base-content/70 hover:underline">
        ← {@subject.name}
      </.link>
      <.header>
        Revert tags
        <:subtitle>
          Undoing puts back only the fields a change set, and keeps anything edited since. Going back
          to how it was found restores every file exactly.
        </:subtitle>
      </.header>

      <div :if={!@plan} class="space-y-6">
        <div class="flex flex-wrap gap-2">
          <button
            :if={@history != []}
            id="undo-last"
            phx-click="plan"
            phx-value-mode="last"
            class="btn btn-sm"
          >
            <.icon name="hero-arrow-uturn-left" class="size-4" /> Undo the last change
          </button>
          <button id="back-to-found" phx-click="plan" phx-value-mode="baseline" class="btn btn-sm">
            <.icon name="hero-clock" class="size-4" /> Back to how it was found
          </button>
        </div>

        <section>
          <h2 class="mb-2 font-semibold">Tag history</h2>
          <p :if={@history == []} class="text-sm text-base-content/60">
            SongOrbit hasn't changed these tags yet.
          </p>
          <ol
            :if={@history != []}
            id="tag-history"
            class="divide-y divide-base-300 rounded-box border border-base-300"
          >
            <li
              :for={change <- @history}
              id={"change-#{change.id}"}
              class="flex flex-wrap items-center gap-3 px-4 py-2 text-sm"
            >
              <div class="min-w-0 flex-1">
                <p class="font-medium">{change.summary}</p>
                <p class="text-xs text-base-content/60">
                  {Format.datetime(change.inserted_at)}
                  <span :if={change.user}>· {change.user.username}</span> · {counts(change)}
                </p>
              </div>
              <button
                id={"undo-#{change.id}"}
                phx-click="plan"
                phx-value-mode="undo"
                phx-value-change={change.id}
                class="btn btn-xs"
              >
                Undo just this
              </button>
              <button
                id={"before-#{change.id}"}
                phx-click="plan"
                phx-value-mode="before"
                phx-value-change={change.id}
                class="btn btn-xs btn-ghost"
              >
                Back to before this
              </button>
            </li>
          </ol>
        </section>
      </div>

      <div :if={@plan}>
        <h2 id="revert-summary" class="mb-3 font-semibold">{@plan.summary}</h2>
        <.tag_preview plan={@plan} />
      </div>
    </Layouts.app>
    """
  end

  defp counts(change) do
    change.files
    |> Enum.frequencies_by(& &1.status)
    |> Enum.map_join(", ", fn {status, n} -> "#{n} #{status}" end)
  end
end
