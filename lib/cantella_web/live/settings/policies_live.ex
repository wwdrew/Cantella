defmodule CantellaWeb.Settings.PoliciesLive do
  @moduledoc """
  Settings → Policies: standing rules that propose Tag Changes on a
  schedule. An Editor still writes them; nothing is silent.
  """
  use CantellaWeb, :live_view

  alias Cantella.Policies

  on_mount {CantellaWeb.UserAuth, {:require, :manage_settings}}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Policies") |> load()}
  end

  defp load(socket), do: assign(socket, :policies, Policies.list())

  @impl true
  def handle_event("enabled", %{"id" => id, "on" => on}, socket) do
    case Policies.set_enabled(socket.assigns.current_scope, id, on == "true") do
      :ok -> {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
      {:error, _} -> {:noreply, put_flash(socket, :error, "Couldn't save that Policy.")}
    end
  end

  def handle_event("run", %{"id" => id}, socket) do
    case Policies.run(socket.assigns.current_scope, id) do
      {:ok, 0} ->
        {:noreply, socket |> put_flash(:info, "Nothing new to propose.") |> load()}

      {:ok, n} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           ngettext("Proposed 1 Tag Change.", "Proposed %{count} Tag Changes.", n)
         )
         |> load()}

      {:error, :disabled} ->
        {:noreply, put_flash(socket, :error, "Switch the Policy on first.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Couldn't run that Policy.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        Policies
        <:subtitle>
          Standing rules that check the library and propose Tag Changes. Nothing is written
          until you approve it — the same Unwritten queue as hand edits.
        </:subtitle>
      </.header>

      <ul id="policies" class="row-list mt-6">
        <li :for={policy <- @policies} id={"policy-#{policy.id}"} class="px-4 py-4 space-y-2">
          <div class="flex flex-wrap items-start justify-between gap-3">
            <div class="min-w-0 flex-1 space-y-1">
              <h2 class="font-semibold">{policy.name}</h2>
              <p class="text-sm text-muted">{policy.summary}</p>
              <p class="text-sm">
                <span :if={policy.waiting > 0}>
                  {ngettext(
                    "1 Release waiting",
                    "%{count} Releases waiting",
                    policy.waiting
                  )}
                </span>
                <span :if={policy.waiting == 0} class="text-muted">Nothing waiting</span>
                <span :if={policy.last_run_at} class="text-muted">
                  · last ran {Calendar.strftime(policy.last_run_at, "%d %b %Y %H:%M")}
                </span>
              </p>
            </div>
            <div class="flex items-center gap-3 shrink-0">
              <label class="flex items-center gap-2 text-sm">
                <input
                  type="checkbox"
                  id={"policy-#{policy.id}-toggle"}
                  class="toggle toggle-sm"
                  checked={policy.enabled}
                  phx-click="enabled"
                  phx-value-id={policy.id}
                  phx-value-on={to_string(!policy.enabled)}
                /> On
              </label>
              <button
                id={"policy-#{policy.id}-run"}
                type="button"
                class="btn btn-sm"
                phx-click="run"
                phx-value-id={policy.id}
                disabled={!policy.enabled}
              >
                Run now
              </button>
            </div>
          </div>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
