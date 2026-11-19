defmodule CantellaWeb.Settings.IntegrationsLive do
  @moduledoc """
  How Cantella is connected to Discogs, MusicBrainz, ListenBrainz,
  Last.fm, Deezer, TIDAL, Apple Music and AcoustID, live as requests go. ListenBrainz
  and Deezer need no key, so they're turned on and off here, as is the
  catalogue country streaming services are asked in.
  """
  use CantellaWeb, :live_view

  alias Cantella.{
    AcoustID,
    Activity,
    AppleMusic,
    Deezer,
    Discogs,
    ExternalLink,
    LastFm,
    ListenBrainz,
    MusicBrainz,
    Repo,
    Tidal
  }

  alias Cantella.Discover.Similar

  alias CantellaWeb.Format

  import Ecto.Query

  on_mount {CantellaWeb.UserAuth, {:require, :manage_settings}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Discogs.subscribe()
      MusicBrainz.subscribe()
      AcoustID.subscribe()
      ListenBrainz.subscribe()
      LastFm.subscribe()
      Deezer.subscribe()
      Tidal.subscribe()
      AppleMusic.subscribe()
      Activity.subscribe()
    end

    {:ok, socket |> assign(:page_title, "Integrations") |> load()}
  end

  @impl true
  def handle_info({:discogs, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:musicbrainz, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:acoustid, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:listenbrainz, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:lastfm, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:deezer, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:tidal, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:apple_music, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info(:activity_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  defp load(socket) do
    links =
      Repo.all(
        from l in ExternalLink,
          where: l.status == :linked,
          group_by: [l.source, l.subject_type],
          select: {{l.source, l.subject_type}, count()}
      )
      |> Map.new()

    assign(socket,
      status: Discogs.status(),
      queued: Discogs.queued(),
      linked_artists: Map.get(links, {"discogs", "artist"}, 0),
      linked_releases: Map.get(links, {"discogs", "release"}, 0),
      musicbrainz: MusicBrainz.status(),
      musicbrainz_queued: MusicBrainz.queued(),
      musicbrainz_artists: Map.get(links, {"musicbrainz", "artist"}, 0),
      musicbrainz_releases: Map.get(links, {"musicbrainz", "release"}, 0),
      listenbrainz: ListenBrainz.status(),
      lastfm: LastFm.status(),
      deezer: Deezer.status(),
      tidal: Tidal.status(),
      apple_music: AppleMusic.status(),
      country: Similar.country(),
      acoustid: AcoustID.status(),
      acoustid_queued: AcoustID.queued()
    )
  end

  @impl true
  def handle_event("listenbrainz", %{"enabled" => enabled}, socket) do
    :ok = ListenBrainz.set_enabled(socket.assigns.current_scope, enabled == "true")
    {:noreply, load(socket)}
  end

  def handle_event("country", %{"country" => code}, socket) do
    case Similar.set_country(socket.assigns.current_scope, code) do
      :ok -> {:noreply, socket |> put_flash(:info, "Catalogue country saved.") |> load()}
      _ -> {:noreply, put_flash(socket, :error, "Use a two-letter country code, such as GB.")}
    end
  end

  def handle_event("deezer", %{"enabled" => enabled}, socket) do
    :ok = Deezer.set_enabled(socket.assigns.current_scope, enabled == "true")
    {:noreply, load(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Integrations
        <:subtitle>Where Cantella looks things up. Each works on its own.</:subtitle>
      </.header>

      <section id="discogs" class="space-y-2 rounded-box border border-base-300 p-4">
        <h2 class="font-semibold">Discogs</h2>

        <%= cond do %>
          <% !@status.configured -> %>
            <p id="discogs-status" data-status="not-configured" class="text-sm">
              Not connected: set <code class="font-mono">DISCOGS_TOKEN</code>
              to a Discogs personal access token and restart Cantella.
            </p>
          <% @status.refused -> %>
            <p id="discogs-status" data-status="refused" class="text-sm text-error">
              <.icon name="hero-exclamation-triangle" class="size-4" />
              Discogs refused the token. Check <code class="font-mono">DISCOGS_TOKEN</code>
              and restart Cantella. Discogs work is paused until then.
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

      <section id="musicbrainz" class="space-y-2 rounded-box border border-base-300 p-4">
        <h2 class="font-semibold">MusicBrainz</h2>

        <%= if @musicbrainz.configured do %>
          <p id="musicbrainz-status" data-status="connected" class="text-sm">
            <.icon name="hero-check-circle" class="size-4 text-success" /> On, contactable at
            <span class="font-medium">{@musicbrainz.contact}</span>
          </p>
        <% else %>
          <p id="musicbrainz-status" data-status="not-configured" class="text-sm">
            Off: set <code class="font-mono">MUSICBRAINZ_CONTACT</code>
            to an email address or URL MusicBrainz can reach you at, and restart Cantella.
            No account or key is needed.
          </p>
        <% end %>

        <dl :if={@musicbrainz.configured} class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-sm">
          <dt class="text-base-content/60">Last answer</dt>
          <dd id="musicbrainz-last-answer">{Format.datetime(@musicbrainz.last_ok_at) || "Never"}</dd>
          <dt :if={@musicbrainz.failing_since} class="text-base-content/60">Not answering since</dt>
          <dd :if={@musicbrainz.failing_since} id="musicbrainz-failing" class="text-warning">
            {Format.datetime(@musicbrainz.failing_since)} · trying again every minute
          </dd>
          <dt class="text-base-content/60">Queued requests</dt>
          <dd id="musicbrainz-queued">{@musicbrainz_queued}</dd>
          <dt class="text-base-content/60">Linked</dt>
          <dd id="musicbrainz-linked">
            {ngettext("1 Artist", "%{count} Artists", @musicbrainz_artists)}, {ngettext(
              "1 Release",
              "%{count} Releases",
              @musicbrainz_releases
            )}
          </dd>
        </dl>
      </section>

      <section id="listenbrainz" class="space-y-2 rounded-box border border-base-300 p-4">
        <h2 class="font-semibold">ListenBrainz</h2>
        <p class="text-sm text-base-content/70">
          Similar artists for Discover, from what ListenBrainz's listeners play together. No key
          needed; only artists with a MusicBrainz link are looked up, and no one's listens are read.
        </p>

        <form id="listenbrainz-form" phx-change="listenbrainz">
          <input type="hidden" name="enabled" value="false" />
          <label class="flex items-center gap-2 text-sm">
            <input
              id="listenbrainz-enabled"
              type="checkbox"
              name="enabled"
              value="true"
              checked={@listenbrainz.enabled}
              class="toggle toggle-sm"
            /> Ask ListenBrainz for similar artists
          </label>
        </form>

        <dl :if={@listenbrainz.enabled} class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-sm">
          <dt class="text-base-content/60">Last answer</dt>
          <dd id="listenbrainz-last-answer">
            {Format.datetime(@listenbrainz.last_ok_at) || "Never"}
          </dd>
          <dt :if={@listenbrainz.failing_since} class="text-base-content/60">
            Not answering since
          </dt>
          <dd :if={@listenbrainz.failing_since} id="listenbrainz-failing" class="text-warning">
            {Format.datetime(@listenbrainz.failing_since)} · tried again at the next refresh
          </dd>
        </dl>
      </section>

      <section id="lastfm" class="space-y-2 rounded-box border border-base-300 p-4">
        <h2 class="font-semibold">Last.fm</h2>

        <%= cond do %>
          <% !@lastfm.configured -> %>
            <p id="lastfm-status" data-status="not-configured" class="text-sm">
              Off: set <code class="font-mono">LASTFM_KEY</code>
              to a Last.fm API key from last.fm/api and restart Cantella. From 1 December 2026,
              a key works only while its Last.fm account has Pro. It's asked only which artists
              are similar to yours, for Discover; no one's scrobbles are read.
            </p>
          <% @lastfm.refused -> %>
            <p id="lastfm-status" data-status="refused" class="text-sm text-error">
              <.icon name="hero-exclamation-triangle" class="size-4" />
              Last.fm refused the key. Check <code class="font-mono">LASTFM_KEY</code>, and that its account has Pro (needed
              from 1 December 2026), then restart Cantella. Last.fm isn't asked until then.
            </p>
          <% true -> %>
            <p id="lastfm-status" data-status="connected" class="text-sm">
              <.icon name="hero-check-circle" class="size-4 text-success" /> On
            </p>
        <% end %>

        <dl :if={@lastfm.configured} class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-sm">
          <dt class="text-base-content/60">Last answer</dt>
          <dd id="lastfm-last-answer">{Format.datetime(@lastfm.last_ok_at) || "Never"}</dd>
          <dt :if={@lastfm.failing_since} class="text-base-content/60">Not answering since</dt>
          <dd :if={@lastfm.failing_since} id="lastfm-failing" class="text-warning">
            {Format.datetime(@lastfm.failing_since)} · tried again at the next refresh
          </dd>
        </dl>
      </section>

      <section id="deezer" class="space-y-2 rounded-box border border-base-300 p-4">
        <h2 class="font-semibold">Deezer</h2>
        <p class="text-sm text-base-content/70">
          Similar artists for Discover, from Deezer's related artists. No key needed. Each artist is
          found through its MusicBrainz link to Deezer, or else by an exact name match.
        </p>

        <form id="deezer-form" phx-change="deezer">
          <input type="hidden" name="enabled" value="false" />
          <label class="flex items-center gap-2 text-sm">
            <input
              id="deezer-enabled"
              type="checkbox"
              name="enabled"
              value="true"
              checked={@deezer.enabled}
              class="toggle toggle-sm"
            /> Ask Deezer for similar artists
          </label>
        </form>

        <dl :if={@deezer.enabled} class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-sm">
          <dt class="text-base-content/60">Last answer</dt>
          <dd id="deezer-last-answer">{Format.datetime(@deezer.last_ok_at) || "Never"}</dd>
          <dt :if={@deezer.failing_since} class="text-base-content/60">Not answering since</dt>
          <dd :if={@deezer.failing_since} id="deezer-failing" class="text-warning">
            {Format.datetime(@deezer.failing_since)} · tried again at the next refresh
          </dd>
        </dl>
      </section>

      <section id="tidal" class="space-y-2 rounded-box border border-base-300 p-4">
        <h2 class="font-semibold">TIDAL</h2>

        <%= cond do %>
          <% !@tidal.configured -> %>
            <p id="tidal-status" data-status="not-configured" class="text-sm">
              Off: set <code class="font-mono">TIDAL_CLIENT_ID</code>
              and <code class="font-mono">TIDAL_CLIENT_SECRET</code>
              to an app's credentials from developer.tidal.com and restart Cantella. No one signs
              in to TIDAL; it's asked only which artists are similar to yours, for those
              MusicBrainz links to TIDAL.
            </p>
          <% @tidal.refused -> %>
            <p id="tidal-status" data-status="refused" class="text-sm text-error">
              <.icon name="hero-exclamation-triangle" class="size-4" />
              TIDAL refused the credentials. Check <code class="font-mono">TIDAL_CLIENT_ID</code>
              and <code class="font-mono">TIDAL_CLIENT_SECRET</code>
              and restart Cantella. TIDAL isn't asked until then.
            </p>
          <% true -> %>
            <p id="tidal-status" data-status="connected" class="text-sm">
              <.icon name="hero-check-circle" class="size-4 text-success" /> On
            </p>
        <% end %>

        <dl :if={@tidal.configured} class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-sm">
          <dt class="text-base-content/60">Last answer</dt>
          <dd id="tidal-last-answer">{Format.datetime(@tidal.last_ok_at) || "Never"}</dd>
          <dt :if={@tidal.failing_since} class="text-base-content/60">Not answering since</dt>
          <dd :if={@tidal.failing_since} id="tidal-failing" class="text-warning">
            {Format.datetime(@tidal.failing_since)} · tried again at the next refresh
          </dd>
        </dl>
      </section>

      <section id="apple-music" class="space-y-2 rounded-box border border-base-300 p-4">
        <h2 class="font-semibold">Apple Music</h2>

        <%= cond do %>
          <% !@apple_music.configured -> %>
            <p id="apple-music-status" data-status="not-configured" class="text-sm">
              Off: set <code class="font-mono">APPLE_MUSIC_TEAM_ID</code>,
              <code class="font-mono">APPLE_MUSIC_KEY_ID</code>
              and <code class="font-mono">APPLE_MUSIC_PRIVATE_KEY</code>
              (a MusicKit key's .p8 contents, from an Apple Developer Program membership) and
              restart Cantella. It's asked only which artists are similar to yours.
            </p>
          <% @apple_music.refused -> %>
            <p id="apple-music-status" data-status="refused" class="text-sm text-error">
              <.icon name="hero-exclamation-triangle" class="size-4" />
              Apple Music refused the key. Check the three
              <code class="font-mono">APPLE_MUSIC_*</code>
              settings and restart Cantella. Apple Music isn't asked until then.
            </p>
          <% true -> %>
            <p id="apple-music-status" data-status="connected" class="text-sm">
              <.icon name="hero-check-circle" class="size-4 text-success" /> On
            </p>
        <% end %>

        <dl
          :if={@apple_music.configured}
          class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-sm"
        >
          <dt class="text-base-content/60">Last answer</dt>
          <dd id="apple-music-last-answer">
            {Format.datetime(@apple_music.last_ok_at) || "Never"}
          </dd>
          <dt :if={@apple_music.failing_since} class="text-base-content/60">
            Not answering since
          </dt>
          <dd :if={@apple_music.failing_since} id="apple-music-failing" class="text-warning">
            {Format.datetime(@apple_music.failing_since)} · tried again at the next refresh
          </dd>
        </dl>
      </section>

      <section id="catalogue-country" class="space-y-2 rounded-box border border-base-300 p-4">
        <h2 class="font-semibold">Catalogue country</h2>
        <p class="text-sm text-base-content/70">
          Streaming services hold a different catalogue in each country. TIDAL and Apple Music are
          asked about yours.
        </p>
        <form id="country-form" phx-submit="country" class="flex items-center gap-2">
          <input
            id="country"
            type="text"
            name="country"
            value={@country}
            maxlength="2"
            class="input input-sm w-20 uppercase"
            aria-label="Country code"
          />
          <button class="btn btn-sm">Save</button>
        </form>
      </section>

      <section id="acoustid" class="space-y-2 rounded-box border border-base-300 p-4">
        <h2 class="font-semibold">AcoustID</h2>

        <%= cond do %>
          <% !@acoustid.configured -> %>
            <p id="acoustid-status" data-status="not-configured" class="text-sm">
              Off: set <code class="font-mono">ACOUSTID_KEY</code>
              to an AcoustID application key (free from acoustid.org) and restart Cantella.
              Fingerprints are made on this machine; only the lookup goes to AcoustID.
            </p>
          <% @acoustid.refused -> %>
            <p id="acoustid-status" data-status="refused" class="text-sm text-error">
              <.icon name="hero-exclamation-triangle" class="size-4" />
              AcoustID refused the key. Check <code class="font-mono">ACOUSTID_KEY</code>
              and restart Cantella. AcoustID work is paused until then.
            </p>
          <% true -> %>
            <p id="acoustid-status" data-status="connected" class="text-sm">
              <.icon name="hero-check-circle" class="size-4 text-success" /> On
            </p>
        <% end %>

        <dl :if={@acoustid.configured} class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-sm">
          <dt class="text-base-content/60">Last answer</dt>
          <dd id="acoustid-last-answer">{Format.datetime(@acoustid.last_ok_at) || "Never"}</dd>
          <dt :if={@acoustid.failing_since} class="text-base-content/60">Not answering since</dt>
          <dd :if={@acoustid.failing_since} id="acoustid-failing" class="text-warning">
            {Format.datetime(@acoustid.failing_since)} · trying again every minute
          </dd>
          <dt class="text-base-content/60">Queued</dt>
          <dd id="acoustid-queued">{@acoustid_queued}</dd>
          <dt class="text-base-content/60">Identified</dt>
          <dd id="acoustid-identified">
            {@acoustid.identified} of {ngettext(
              "1 track looked up",
              "%{count} tracks looked up",
              @acoustid.looked_up
            )}
          </dd>
        </dl>
      </section>
    </Layouts.app>
    """
  end
end
