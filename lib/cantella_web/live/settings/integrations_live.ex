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
    Tidal
  }

  alias Cantella.Discover.Similar

  alias CantellaWeb.Format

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
      Cantella.ArtistProfiles.subscribe()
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
  def handle_info({:artist_profiles, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:tidal, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:apple_music, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info(:activity_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  defp load(socket) do
    links = ExternalLink.linked_counts()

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
      artist_profiles: Cantella.ArtistProfiles.status(),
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

  def handle_event("artist-profiles", %{"enabled" => enabled}, socket) do
    :ok = Cantella.ArtistProfiles.set_enabled(socket.assigns.current_scope, enabled == "true")
    {:noreply, load(socket)}
  end

  def handle_event("deezer", %{"enabled" => enabled}, socket) do
    :ok = Deezer.set_enabled(socket.assigns.current_scope, enabled == "true")
    {:noreply, load(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        Integrations
        <:subtitle>Where Cantella looks things up. Each works on its own.</:subtitle>
      </.header>

      <.source_card
        id="discogs"
        name="Discogs"
        status={
          cond do
            !@status.configured -> :not_configured
            @status.refused -> :refused
            @status.username -> :connected
            true -> :checking
          end
        }
        last_label="Last refresh"
        last_ok_at={@status.last_ok_at}
        failing_since={@status.failing_since}
        retry="trying again every minute"
      >
        <:off>
          Not connected: set <code class="font-mono">DISCOGS_TOKEN</code>
          to a Discogs personal access token and restart Cantella.
        </:off>
        <:refused>
          Discogs refused the token. Check <code class="font-mono">DISCOGS_TOKEN</code>
          and restart Cantella. Discogs work is paused until then.
        </:refused>
        <:connected>
          Connected as <span class="font-medium">{@status.username}</span>
        </:connected>
        <:fact label="Queued requests" id="discogs-queued">{@queued}</:fact>
        <:fact label="Linked" id="discogs-linked">{linked(@linked_artists, @linked_releases)}</:fact>
      </.source_card>

      <.source_card
        id="musicbrainz"
        name="MusicBrainz"
        status={if @musicbrainz.configured, do: :connected, else: :not_configured}
        last_ok_at={@musicbrainz.last_ok_at}
        failing_since={@musicbrainz.failing_since}
        retry="trying again every minute"
      >
        <:off>
          Off: set <code class="font-mono">MUSICBRAINZ_CONTACT</code>
          to an email address or URL MusicBrainz can reach you at, and restart Cantella.
          No account or key is needed.
        </:off>
        <:connected>
          On, contactable at <span class="font-medium">{@musicbrainz.contact}</span>
        </:connected>
        <:fact label="Queued requests" id="musicbrainz-queued">{@musicbrainz_queued}</:fact>
        <:fact label="Linked" id="musicbrainz-linked">
          {linked(@musicbrainz_artists, @musicbrainz_releases)}
        </:fact>
      </.source_card>

      <.source_card
        id="listenbrainz"
        name="ListenBrainz"
        toggle={%{event: "listenbrainz", on: @listenbrainz.enabled}}
        last_ok_at={@listenbrainz.last_ok_at}
        failing_since={@listenbrainz.failing_since}
      >
        <:about>
          Similar artists for Discover, from what ListenBrainz's listeners play together. No key
          needed; only artists with a MusicBrainz link are looked up, and no one's listens are read.
        </:about>
        <:switch>Ask ListenBrainz for similar artists</:switch>
      </.source_card>

      <.source_card
        id="lastfm"
        name="Last.fm"
        status={status(@lastfm)}
        last_ok_at={@lastfm.last_ok_at}
        failing_since={@lastfm.failing_since}
      >
        <:off>
          Off: set <code class="font-mono">LASTFM_KEY</code>
          to a Last.fm API key from last.fm/api and restart Cantella. From 1 December 2026,
          a key works only while its Last.fm account has Pro. It's asked only which artists
          are similar to yours, for Discover; no one's scrobbles are read.
        </:off>
        <:refused>
          Last.fm refused the key. Check <code class="font-mono">LASTFM_KEY</code>, and that its
          account has Pro (needed from 1 December 2026), then restart Cantella. Last.fm isn't
          asked until then.
        </:refused>
      </.source_card>

      <.source_card
        id="artist-profiles"
        name="Wikipedia and Wikimedia Commons"
        toggle={%{event: "artist-profiles", on: @artist_profiles.enabled}}
        last_ok_at={@artist_profiles.last_ok_at}
        failing_since={@artist_profiles.failing_since}
      >
        <:about>
          Artist photos and summaries. No key needed. MusicBrainz's link to Wikidata leads to
          the artist's Wikipedia summary and a Commons photo, kept with its credit and licence.
          Deezer's picture stands in when there isn't one, by an exact name match. Only
          Cantella's own records change; no file does.
        </:about>
        <:switch>Look up artist photos and summaries</:switch>
      </.source_card>

      <.source_card
        id="deezer"
        name="Deezer"
        toggle={%{event: "deezer", on: @deezer.enabled}}
        last_ok_at={@deezer.last_ok_at}
        failing_since={@deezer.failing_since}
      >
        <:about>
          Similar artists for Discover, from Deezer's related artists. No key needed. Each artist is
          found through its MusicBrainz link to Deezer, or else by an exact name match.
        </:about>
        <:switch>Ask Deezer for similar artists</:switch>
      </.source_card>

      <.source_card
        id="tidal"
        name="TIDAL"
        status={status(@tidal)}
        last_ok_at={@tidal.last_ok_at}
        failing_since={@tidal.failing_since}
      >
        <:off>
          Off: set <code class="font-mono">TIDAL_CLIENT_ID</code>
          and <code class="font-mono">TIDAL_CLIENT_SECRET</code>
          to an app's credentials from developer.tidal.com and restart Cantella. No one signs
          in to TIDAL; it's asked only which artists are similar to yours, for those
          MusicBrainz links to TIDAL.
        </:off>
        <:refused>
          TIDAL refused the credentials. Check <code class="font-mono">TIDAL_CLIENT_ID</code>
          and <code class="font-mono">TIDAL_CLIENT_SECRET</code>
          and restart Cantella. TIDAL isn't asked until then.
        </:refused>
      </.source_card>

      <.source_card
        id="apple-music"
        name="Apple Music"
        status={status(@apple_music)}
        last_ok_at={@apple_music.last_ok_at}
        failing_since={@apple_music.failing_since}
      >
        <:off>
          Off: set <code class="font-mono">APPLE_MUSIC_TEAM_ID</code>,
          <code class="font-mono">APPLE_MUSIC_KEY_ID</code>
          and <code class="font-mono">APPLE_MUSIC_PRIVATE_KEY</code>
          (a MusicKit key's .p8 contents, from an Apple Developer Program membership) and
          restart Cantella. It's asked only which artists are similar to yours.
        </:off>
        <:refused>
          Apple Music refused the key. Check the three <code class="font-mono">APPLE_MUSIC_*</code>
          settings and restart Cantella. Apple Music isn't asked until then.
        </:refused>
      </.source_card>

      <.panel id="catalogue-country" title="Catalogue country">
        <p class="text-sm text-subtle">
          The country TIDAL and Apple Music are asked about.
          <.info>Streaming services hold a different catalogue in each country.</.info>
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
      </.panel>

      <.source_card
        id="acoustid"
        name="AcoustID"
        status={status(@acoustid)}
        last_ok_at={@acoustid.last_ok_at}
        failing_since={@acoustid.failing_since}
        retry="trying again every minute"
      >
        <:off>
          Off: set <code class="font-mono">ACOUSTID_KEY</code>
          to an AcoustID application key (free from acoustid.org) and restart Cantella.
          Fingerprints are made on this machine; only the lookup goes to AcoustID.
        </:off>
        <:refused>
          AcoustID refused the key. Check <code class="font-mono">ACOUSTID_KEY</code>
          and restart Cantella. AcoustID work is paused until then.
        </:refused>
        <:fact label="Queued" id="acoustid-queued">{@acoustid_queued}</:fact>
        <:fact label="Identified" id="acoustid-identified">
          {@acoustid.identified} of {ngettext(
            "1 track looked up",
            "%{count} tracks looked up",
            @acoustid.looked_up
          )}
        </:fact>
      </.source_card>
    </Layouts.app>
    """
  end

  defp status(%{configured: false}), do: :not_configured
  defp status(%{refused: true}), do: :refused
  defp status(_on), do: :connected

  defp linked(artists, releases),
    do:
      "#{ngettext("1 Artist", "%{count} Artists", artists)}, #{ngettext("1 Release", "%{count} Releases", releases)}"

  # One outside source: how it's switched on (an environment variable's
  # status line, or a switch here), and how it last answered.
  attr :id, :string, required: true
  attr :name, :string, required: true

  attr :status, :atom,
    default: nil,
    doc: ":not_configured, :refused, :connected or :checking; nil for a source with a switch"

  attr :toggle, :map, default: nil, doc: "%{event, on} for a source switched on here"
  attr :last_label, :string, default: "Last answer"
  attr :last_ok_at, :any, default: nil
  attr :failing_since, :any, default: nil
  attr :retry, :string, default: "tried again at the next refresh"

  slot :about
  slot :off
  slot :refused
  slot :connected
  slot :switch

  slot :fact do
    attr :label, :string, required: true
    attr :id, :string
  end

  defp source_card(assigns) do
    assigns =
      assign(
        assigns,
        :on,
        if(assigns.toggle,
          do: assigns.toggle.on,
          else: assigns.status in [:connected, :refused, :checking]
        )
      )

    ~H"""
    <.panel id={@id} title={@name}>
      <.info :for={about <- @about}>{render_slot(about)}</.info>

      <p
        :if={@status == :not_configured}
        id={"#{@id}-status"}
        data-status="not-configured"
        class="text-sm"
      >
        {render_slot(@off)}
      </p>
      <p
        :if={@status == :refused}
        id={"#{@id}-status"}
        data-status="refused"
        class="text-sm text-error"
      >
        <.icon name="hero-exclamation-triangle" class="size-4" /> {render_slot(@refused)}
      </p>
      <p :if={@status == :connected} id={"#{@id}-status"} data-status="connected" class="text-sm">
        <.icon name="hero-check-circle" class="size-4 text-success" />
        <%= if @connected != [] do %>
          {render_slot(@connected)}
        <% else %>
          On
        <% end %>
      </p>
      <p
        :if={@status == :checking}
        id={"#{@id}-status"}
        data-status="checking"
        class="text-sm text-subtle"
      >
        <span class="loading loading-spinner loading-xs" /> Checking the connection…
      </p>

      <form :if={@toggle} id={"#{@id}-form"} phx-change={@toggle.event}>
        <input type="hidden" name="enabled" value="false" />
        <label class="flex items-center gap-2 text-sm">
          <input
            id={"#{@id}-enabled"}
            type="checkbox"
            name="enabled"
            value="true"
            checked={@toggle.on}
            class="toggle toggle-sm"
          /> {render_slot(@switch)}
        </label>
      </form>

      <.facts :if={@on}>
        <:fact label={@last_label} id={"#{@id}-#{last_id(@last_label)}"}>
          {Format.datetime(@last_ok_at) || "Never"}
        </:fact>
        <:fact
          :if={@failing_since}
          label="Not answering since"
          id={"#{@id}-failing"}
          class="text-warning"
        >
          {Format.datetime(@failing_since)} · {@retry}
        </:fact>
        <:fact :for={fact <- @fact} label={fact.label} id={fact[:id]}>{render_slot(fact)}</:fact>
      </.facts>
    </.panel>
    """
  end

  defp last_id("Last refresh"), do: "last-refresh"
  defp last_id(_answer), do: "last-answer"
end
