defmodule CantellaWeb.Catalogue.DiscographyAlbumLive do
  @moduledoc """
  An album from an artist's Discography that isn't in the library (#169):
  its cover, year and kind, how you own it on the shelf, its editions, and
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
        [release | _] ->
          {:ok, push_navigate(socket, to: ~p"/releases/#{release.id}")}

        [] ->
          if connected?(socket) do
            Discogs.subscribe()
            Cantella.Acquisition.subscribe()
          end

          {:ok,
           socket
           |> assign(
             page_title: entry.item.title,
             artist: artist,
             releases: releases,
             key: {type, item},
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
    {kind, message} = handle_discogs_event(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load()}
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

        <div class="flex flex-col gap-6 sm:flex-row sm:items-end">
          <div class="relative size-48 shrink-0 overflow-hidden rounded-2xl bg-base-300 shadow-xl sm:size-56">
            <img
              :if={@entry.item.thumb}
              src={@entry.item.thumb}
              alt={@entry.item.title}
              referrerpolicy="no-referrer"
              class={["size-full object-cover", !@collected && "grayscale"]}
            />
            <div
              :if={!@entry.item.thumb}
              class="grid size-full place-items-center text-base-content/30"
            >
              <.icon name="hero-musical-note" class="size-1/3" />
            </div>
            <.media_icons media={@media} class="absolute top-2 left-2" />
          </div>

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
              <span :if={@collected} id="album-collected" class="badge badge-success badge-soft gap-1">
                <.icon name="hero-check-mini" class="size-3.5" /> On your shelf
              </span>
              <span :if={!@collected} id="album-missing" class="badge badge-ghost">
                Not in your library
              </span>
              <span :if={@entry.not_interested} class="badge badge-ghost">Not interested</span>
              <a
                :for={{type, id} <- Map.get(@entry, :keys, [])}
                href={item_url(%{item_type: type, discogs_id: id})}
                target="_blank"
                rel="noopener"
                class="badge badge-ghost gap-1 text-muted hover:text-base-content"
              >
                {if type == "release-group", do: "MusicBrainz", else: "Discogs"}
                <.icon name="hero-arrow-up-right-mini" class="size-3.5" />
              </a>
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

      <.panel :if={@collected} id="album-shelf" title="On your shelf">
        <ul class="space-y-1 text-sm">
          <li :for={item <- @entry.discogs_lists.collection} class="flex items-center gap-3">
            <.media_icons media={Collection.media(item)} />
            <span>{item.formats}</span>
            <span :if={item.year} class="text-muted">· {item.year}</span>
          </li>
        </ul>
      </.panel>

      <div :if={@entry.item.item_type in ["master", "release-group"]} class="space-y-3">
        <.album_completionist entry={@entry} />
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
end
