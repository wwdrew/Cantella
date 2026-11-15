defmodule SongOrbitWeb.Settings.IntegrationsLive do
  @moduledoc "How SongOrbit is connected to Discogs, live as requests go."
  use SongOrbitWeb, :live_view

  alias SongOrbit.{Activity, Discogs, ExternalLink, Repo}
  alias SongOrbitWeb.Format

  import Ecto.Query

  on_mount {SongOrbitWeb.UserAuth, {:require, :manage_settings}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Discogs.subscribe()
      Activity.subscribe()
    end

    {:ok, socket |> assign(:page_title, "Integrations") |> load()}
  end

  @impl true
  def handle_info({:discogs, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info(:activity_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  defp load(socket) do
    links =
      Repo.all(
        from l in ExternalLink,
          where: l.source == "discogs" and l.status == :linked,
          group_by: l.subject_type,
          select: {l.subject_type, count()}
      )
      |> Map.new()

    assign(socket,
      status: Discogs.status(),
      queued: Discogs.queued(),
      linked_artists: Map.get(links, "artist", 0),
      linked_releases: Map.get(links, "release", 0)
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Integrations
        <:subtitle>Where SongOrbit looks things up.</:subtitle>
      </.header>

      <section id="discogs" class="space-y-2 rounded-box border border-base-300 p-4">
        <h2 class="font-semibold">Discogs</h2>

        <%= cond do %>
          <% !@status.configured -> %>
            <p id="discogs-status" data-status="not-configured" class="text-sm">
              Not connected: set <code class="font-mono">DISCOGS_TOKEN</code>
              to a Discogs personal access token and restart SongOrbit.
            </p>
          <% @status.refused -> %>
            <p id="discogs-status" data-status="refused" class="text-sm text-error">
              <.icon name="hero-exclamation-triangle" class="size-4" />
              Discogs refused the token. Check <code class="font-mono">DISCOGS_TOKEN</code>
              and restart SongOrbit. Discogs work is paused until then.
            </p>
          <% @status.username -> %>
            <p id="discogs-status" data-status="connected" class="text-sm">
              <.icon name="hero-check-circle" class="size-4 text-success" /> Connected as
              <span class="font-medium">{@status.username}</span>
            </p>
          <% true -> %>
            <p id="discogs-status" data-status="checking" class="text-sm text-base-content/70">
              <span class="loading loading-spinner loading-xs" /> Checking the connection…
            </p>
        <% end %>

        <dl :if={@status.configured} class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-sm">
          <dt class="text-base-content/60">Last refresh</dt>
          <dd id="discogs-last-refresh">{Format.datetime(@status.last_ok_at) || "Never"}</dd>
          <dt :if={@status.failing_since} class="text-base-content/60">Not answering since</dt>
          <dd :if={@status.failing_since} id="discogs-failing" class="text-warning">
            {Format.datetime(@status.failing_since)} · trying again every minute
          </dd>
          <dt class="text-base-content/60">Queued requests</dt>
          <dd id="discogs-queued">{@queued}</dd>
          <dt class="text-base-content/60">Linked</dt>
          <dd id="discogs-linked">
            {ngettext("1 Artist", "%{count} Artists", @linked_artists)}, {ngettext(
              "1 Release",
              "%{count} Releases",
              @linked_releases
            )}
          </dd>
        </dl>
      </section>
    </Layouts.app>
    """
  end
end
