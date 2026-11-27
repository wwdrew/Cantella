defmodule CantellaWeb.Catalogue.ReplayGainLive do
  @moduledoc """
  Releases whose ReplayGain is missing or out of date (#97, slice 2),
  written per Release or all at once, each as a Tag Change that can be
  undone like any other.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents

  alias Cantella.{Authorization, ReplayGain}

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: ReplayGain.subscribe()
    {:ok, socket |> assign(:page_title, "ReplayGain") |> load()}
  end

  @impl true
  def handle_info({:replaygain, :changed}, socket), do: {:noreply, load(socket)}

  defp load(socket), do: assign(socket, :rows, ReplayGain.needing())

  @impl true
  def handle_event("write", params, socket) do
    ids =
      case params do
        %{"id" => id} -> [id]
        _ -> Enum.map(socket.assigns.rows, &elem(&1, 0).id)
      end

    :ok = ReplayGain.write(socket.assigns.current_scope, ids)

    {:noreply,
     put_flash(
       socket,
       :info,
       "Writing ReplayGain to #{ngettext("1 Release", "%{count} Releases", length(ids))}; see Tag History."
     )}
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :can_edit, Authorization.can?(assigns.current_scope, :edit_library))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:replaygain} />
      <.header>
        ReplayGain
        <:hint>
          Releases whose files have no ReplayGain, only some of it, or ReplayGain that's out of date
          (ReplayGain 1, or more than 1 dB from what Cantella measured). Writing is a Tag Change you
          can undo.
        </:hint>
        <:actions :if={@can_edit and @rows != []}>
          <button id="replaygain-write-all" phx-click="write" class="btn btn-sm btn-primary">
            Write all
          </button>
        </:actions>
      </.header>

      <p :if={@rows == []} id="replaygain-fine" class="text-sm text-muted">
        Every measured Release's ReplayGain is up to date.
      </p>

      <ul class="divide-y divide-base-300 text-sm">
        <li
          :for={{release, statuses} <- @rows}
          id={"replaygain-#{release.id}"}
          class="flex flex-wrap items-baseline gap-2 py-2"
        >
          <.link navigate={~p"/releases/#{release.id}"} class="font-medium hover:underline">
            {release.title}
          </.link>
          <span :if={release.artist} class="text-muted">by {release.artist.name}</span>
          <span :for={status <- statuses} class="badge badge-sm badge-warning badge-soft">
            {CantellaWeb.ReplayGainComponents.status_text(status)}
          </span>
          <button
            :if={@can_edit}
            phx-click="write"
            phx-value-id={release.id}
            class="link ml-auto text-xs"
          >
            {if :missing in statuses, do: "Write", else: "Upgrade"}
          </button>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
