defmodule CantellaWeb.Catalogue.DiscographyAlbumLive do
  @moduledoc """
  An album from an artist's Discography that isn't in the library (#169):
  its cover, year and kind, its tracks (from Discogs or MusicBrainz,
  fetched when first looked at), how you own it on the shelf, its editions, and
  Want, Manual search and Not interested. Discogs and MusicBrainz are only
  small links out; clicking an album never leaves Cantella. One that's in
  the library opens on its Release page instead.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents
  import CantellaWeb.DiscogsComponents

  alias Cantella.{Authorization, Catalogue, Discogs}
  alias Cantella.Acquisition.Wanting
  alias Cantella.Discogs.{Checklist, Collection}

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id, "type" => type, "item" => item}, _session, socket) do
    scope = socket.assigns.current_scope

    with {:ok, %{artist: artist, releases: releases}} <- Catalogue.get_artist(scope, id),
         %{} = entry <- find(scope, artist.id, releases, {type, item}) do
      case entry.owned do
        # Tracking its editions keeps you here, where they're listed.
        [release | _] when not entry.tracked ->
          {:ok, push_navigate(socket, to: ~p"/releases/#{release.id}")}

        _ ->
          if connected?(socket) do
            Discogs.subscribe()
            Cantella.Acquisition.subscribe()
            # Fetched here, after the page shows, never mid-click.
            send(self(), :load_tracks)
          end

          {:ok,
           socket
           |> assign(
             page_title: entry.item.title,
             artist: artist,
             releases: releases,
             key: {type, item},
             tracks: :loading,
             can_edit: Authorization.can?(scope, :edit_library),
             can_search:
               Authorization.can?(scope, :edit_library) and Cantella.Acquisition.configured?()
           )
           |> load(entry)}
      end
    else
      _ ->
        {:ok,
         socket
         |> put_flash(:error, "That album isn't in their Discography.")
         |> push_navigate(to: ~p"/artists/#{id}?tab=discography")}
    end
  end

  defp find(scope, artist_id, releases, key) do
    with %{sections: sections} <- Checklist.checklist(scope, artist_id, releases) do
      Enum.find_value(sections, fn {_kind, entries} ->
        Enum.find(
          entries,
          &(key in Map.get(&1, :keys, [{&1.item.item_type, &1.item.discogs_id}]))
        )
      end)
    end
  end

  defp load(socket, entry \\ nil) do
    %{current_scope: scope, artist: artist, releases: releases, key: key} = socket.assigns
    entry = entry || find(scope, artist.id, releases, key)
    assign(socket, entry: entry, wanted: Wanting.for_artist(artist.id))
  end

  @impl true
  def handle_info(:load_tracks, socket) do
    entry = socket.assigns.entry

    tracks =
      case Cantella.Catalogue.Tracklists.for_item(entry.item, Map.get(entry, :keys, [])) do
        {:ok, tracks} -> tracks
        {:error, _} -> :failed
      end

    {:noreply, assign(socket, :tracks, tracks)}
  end

  def handle_info({source, :changed}, socket) when source in [:discogs, :acquisition],
    do: {:noreply, load(socket)}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("acq-want", params, socket) do
    item = socket.assigns.entry.item

    {:ok, wanted} =
      Wanting.want(socket.assigns.current_scope, %{
        artist_id: socket.assigns.artist.id,
        source: if(item.item_type == "release-group", do: "musicbrainz", else: "discogs"),
        item_type: params["type"],
        item_id: params["id"],
        title: params["title"],
        year: year(params["year"]),
        edition_type: params["edition_type"],
        edition_id: params["edition_id"],
        edition_title: params["edition_title"]
      })

    {:noreply, socket |> put_flash(:info, "Wanted: searching for #{wanted.title}.") |> load()}
  end

  def handle_event("acq-unwant", %{"wanted" => id}, socket) do
    :ok = Wanting.unwant(socket.assigns.current_scope, id)
    {:noreply, socket |> put_flash(:info, "No longer Wanted.") |> load()}
  end

  def handle_event("discogs-" <> _ = event, params, socket) do
    {kind, message} = EventHandlers.Discogs.handle(event, params, socket.assigns.current_scope)
    socket = socket |> put_flash(kind, message) |> load()

    # Stopped tracking an album you own: its Release is the page for it now.
    case socket.assigns.entry do
      %{owned: [release | _], tracked: false} ->
        {:noreply, push_navigate(socket, to: ~p"/releases/#{release.id}")}

      _ ->
        {:noreply, socket}
    end
  end

  defp year(nil), do: nil

  defp year(text) do
    case Integer.parse(to_string(text)) do
      {year, ""} -> year
      _ -> nil
    end
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        collected: Checklist.collected?(assigns.entry),
        media:
          assigns.entry
          |> Map.get(:discogs_lists, %{collection: []})
          |> Map.get(:collection, [])
          |> Enum.flat_map(&Collection.media/1)
          |> Enum.uniq(),
        wanted_entry: Wanting.entry_wanted(assigns.wanted, assigns.entry)
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.link
        navigate={~p"/artists/#{@artist.id}?tab=discography"}
        class="inline-flex items-center gap-1 text-sm text-muted hover:text-base-content"
      >
        <.icon name="hero-chevron-left-mini" class="size-4" /> {@artist.name}'s Discography
      </.link>

      <section
        id="album-hero"
        class="animate-rise relative isolate z-10 rounded-3xl border border-base-300 bg-base-200/60 p-6 sm:p-8"
      >
        <div class="absolute inset-0 -z-10 overflow-hidden rounded-3xl" aria-hidden="true">
          <img
            :if={@entry.item.thumb}
            src={@entry.item.thumb}
            alt=""
            referrerpolicy="no-referrer"
            class="size-full scale-125 object-cover opacity-25 blur-3xl saturate-150"
          />
          <div class="absolute inset-0 bg-linear-to-t from-base-100/90 via-base-100/40 to-transparent" />
        </div>

        <.source_icons
          discogs={source_url(@entry, "discogs")}
          musicbrainz={source_url(@entry, "musicbrainz")}
          class="absolute top-5 right-5"
        />

        <div class="flex flex-col gap-6 sm:flex-row sm:items-end">
          <.cover
            src={@entry.item.thumb}
            alt={@entry.item.title}
            media={@media}
            dimmed={!@collected}
            class="size-48 shrink-0 shadow-xl sm:size-56"
          />

          <div class="min-w-0 flex-1 space-y-2">
            <p class="text-xs font-semibold uppercase tracking-wider text-muted">
              {kind_name(@entry.item.kind) || "Release"}
            </p>
            <h1 class="text-3xl font-semibold leading-tight tracking-tight sm:text-4xl">
              {@entry.item.title}
            </h1>
            <p class="text-subtle">
              by
              <.link navigate={~p"/artists/#{@artist.id}"} class="font-medium hover:underline">
                {@artist.name}
              </.link>
              <span :if={@entry.item.year} class="text-muted">· {@entry.item.year}</span>
            </p>
            <div class="flex flex-wrap items-center gap-2 pt-1">
              <span :if={!@collected} id="album-missing" class="badge badge-ghost">
                Not in your library
              </span>
              <span :if={@entry.not_interested} class="badge badge-ghost">Not interested</span>
              <.completionist_pill
                :if={@entry.item.item_type in ["master", "release-group"]}
                level="master"
                subject={@entry.item.discogs_id}
                value={@entry.completionist}
                effective={@entry.tracked}
              />
            </div>
          </div>

          <div :if={@can_edit} class="flex flex-wrap items-center gap-2">
            <.want_button
              :if={@can_search}
              id="album-want"
              item={@entry.item}
              wanted={@wanted_entry}
              class="btn-sm"
            />
            <.link
              :if={@can_search}
              id="album-search"
              navigate={search_path(@artist, @entry.item)}
              class="btn btn-sm btn-ghost"
            >
              <.icon name="hero-magnifying-glass" class="size-4" /> Manual search
            </.link>
            <button
              id="album-not-interested"
              phx-click="discogs-not-interested"
              phx-value-type={@entry.item.item_type}
              phx-value-id={@entry.item.discogs_id}
              phx-value-skip={to_string(!@entry.not_interested)}
              class="btn btn-sm btn-ghost"
            >
              {if @entry.not_interested, do: "Interested again", else: "Not interested"}
            </button>
          </div>
        </div>
      </section>

      <section id="album-tracks" class="panel space-y-2">
        <div class="flex items-baseline gap-3">
          <h2 class="font-semibold">Tracks</h2>
          <span :if={is_list(@tracks) and @tracks != []} class="text-sm text-muted">
            {ngettext("1 track", "%{count} tracks", length(@tracks))}
            <span :if={total = total_length(@tracks)}>· {CantellaWeb.Format.duration(total)}</span>
          </span>
        </div>
        <div :if={@tracks == :loading} class="space-y-2" id="album-tracks-loading">
          <div :for={_ <- 1..5} class="skeleton h-5 w-full" />
        </div>
        <.empty :if={@tracks == :failed or @tracks == []} id="album-tracks-none">
          No tracklist from Discogs or MusicBrainz for this one.
        </.empty>
        <div :if={is_list(@tracks) and @tracks != []} class="space-y-3">
          <div :for={{disc, tracks} <- by_disc(@tracks)}>
            <p :if={length(by_disc(@tracks)) > 1} class="pb-1 text-xs font-semibold text-subtle">
              Disc {disc}
            </p>
            <ol class="row-list">
              <li
                :for={track <- tracks}
                class="flex items-center gap-3 px-3 py-2 text-sm"
              >
                <span class="min-w-8 shrink-0 whitespace-nowrap text-right tabular-nums text-faint">
                  {track["position"]}
                </span>
                <span class="min-w-0 flex-1 truncate">{track["title"]}</span>
                <span class="w-12 shrink-0 text-right tabular-nums text-muted">
                  {CantellaWeb.Format.duration(track["length_ms"])}
                </span>
              </li>
            </ol>
          </div>
        </div>
      </section>

      <.panel :if={@collected and !@entry.tracked} id="album-shelf" title="On your shelf">
        <ul class="space-y-1 text-sm">
          <li :for={item <- @entry.discogs_lists.collection}>
            <.link
              navigate={version_path(@artist, @key, "discogs", item.discogs_release_id)}
              id={"shelf-#{item.discogs_release_id}"}
              class="-mx-2 flex items-center gap-3 rounded-lg px-2 py-1.5 hover:bg-base-200"
            >
              <.media_icons media={Collection.media(item)} />
              <span class="min-w-0 flex-1 truncate">{item.formats}</span>
              <span :if={item.year} class="text-muted">{item.year}</span>
              <.icon name="hero-chevron-right-mini" class="size-4 text-faint" />
            </.link>
          </li>
        </ul>
      </.panel>

      <div :if={@entry.item.item_type in ["master", "release-group"]} class="space-y-3">
        <.editions
          :if={@entry.tracked}
          entry={@entry}
          artist={@artist}
          can_search={@can_search}
          wanted={@wanted}
        />
      </div>
    </Layouts.app>
    """
  end

  defp by_disc(tracks), do: tracks |> Enum.group_by(& &1["disc"]) |> Enum.sort()

  defp total_length(tracks) do
    lengths = for %{"length_ms" => ms} <- tracks, is_integer(ms), do: ms
    if lengths != [], do: Enum.sum(lengths)
  end

  # Where the album is on each source, when it's there.
  defp source_url(entry, "discogs") do
    Enum.find_value(Map.get(entry, :keys, []), fn
      {type, id} when type in ["master", "release"] ->
        item_url(%{item_type: type, discogs_id: id})

      _ ->
        nil
    end)
  end

  defp source_url(entry, "musicbrainz") do
    Enum.find_value(Map.get(entry, :keys, []), fn
      {"release-group", id} -> item_url(%{item_type: "release-group", discogs_id: id})
      _ -> nil
    end)
  end

  defp version_path(artist, {type, item}, source, id),
    do: ~p"/artists/#{artist.id}/albums/#{type}/#{item}/versions/#{source}/#{id}"
end
