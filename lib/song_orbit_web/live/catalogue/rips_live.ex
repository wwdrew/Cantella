defmodule SongOrbitWeb.Catalogue.RipsLive do
  @moduledoc """
  Releases whose rip logs show something went wrong (#22, decision 4):
  read errors, Test and Copy disagreeing, or a log edited since. Each
  links to its Release, where the whole Rip summary is.
  """
  use SongOrbitWeb, :live_view

  alias SongOrbit.RipLogs

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: RipLogs.subscribe()
    {:ok, socket |> assign(:page_title, "Rip problems") |> load()}
  end

  @impl true
  def handle_info({:rip_logs, :changed}, socket), do: {:noreply, load(socket)}

  defp load(socket), do: assign(socket, :rows, RipLogs.with_problems())

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Rip problems
        <:subtitle>
          What these Releases' rip logs say went wrong when they were ripped, or that a log was
          changed since. Nothing's changed in the files.
        </:subtitle>
      </.header>

      <p :if={@rows == []} id="rips-fine" class="text-sm text-base-content/60">
        No rip log shows a problem.
      </p>

      <ul class="divide-y divide-base-300">
        <li :for={{release, logs} <- @rows} id={"rips-#{release.id}"} class="py-3 text-sm">
          <.link navigate={~p"/releases/#{release.id}"} class="font-medium hover:underline">
            {release.title}
          </.link>
          <span :if={release.artist} class="text-base-content/60">by {release.artist.name}</span>
          <div :for={log <- logs} class="mt-1">
            <p class="font-mono text-xs text-base-content/60">
              <span :if={log.disc_number} class="font-sans">Disc {log.disc_number} ·</span>
              {Path.basename(log.path)}
            </p>
            <ul class="space-y-0.5 text-warning">
              <li :for={problem <- log.problems}>
                <.icon name="hero-exclamation-triangle" class="size-4" /> {problem}
              </li>
            </ul>
          </div>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
