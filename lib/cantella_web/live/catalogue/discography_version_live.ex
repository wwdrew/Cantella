defmodule CantellaWeb.Catalogue.DiscographyVersionLive do
  @moduledoc """
  One version of a Discography album (#169): a Discogs or MusicBrainz
  release, with its label, catalogue number, country, year, formats,
  barcode and notes, its own tracks, your copies of it on the shelf, and
  Want for that edition. Fetched when first looked at, then kept.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents
  import CantellaWeb.DiscogsComponents

  alias Cantella.{Authorization, Catalogue, Repo}
  alias Cantella.Acquisition.Wanting
  alias Cantella.Catalogue.ReleaseDetails
  alias Cantella.Discogs.{Collection, CollectionItem}

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(
        %{"id" => id, "type" => type, "item" => item, "source" => source, "version" => version},
        _session,
        socket
      )
      when source in ["discogs", "musicbrainz"] do
    case Catalogue.get_artist(socket.assigns.current_scope, id) do
      {:ok, %{artist: artist}} ->
        if connected?(socket), do: send(self(), :load)

        {:ok,
         assign(socket,
           page_title: "Version",
           artist: artist,
           album: {type, item},
           source: source,
           version_id: version,
           details: :loading,
           copies: copies(socket.assigns.current_scope, source, version),
           wanted: Wanting.for_artist(artist.id),
           can_search:
             Authorization.can?(socket.assigns.current_scope, :edit_library) and
               Cantella.Acquisition.configured?()
         )}

      _ ->
        {:ok, push_navigate(socket, to: ~p"/artists")}
    end
  end

  # Your copies of exactly this version, on Discogs.
  defp copies(scope, "discogs", id) do
    import Ecto.Query

    Repo.all(
      from i in CollectionItem,
        join: a in assoc(i, :account),
        where: a.user_id == ^scope.user.id and i.list == "collection",
        where: i.discogs_release_id == ^id
    )
  end

  defp copies(_scope, _source, _id), do: []

  @impl true
  def handle_info(:load, socket) do
    %{source: source, version_id: id} = socket.assigns

    details =
      case if(source == "discogs",
             do: ReleaseDetails.discogs(id),
             else: ReleaseDetails.musicbrainz(id)
           ) do
        {:ok, data} -> ReleaseDetails.version(source, data)
        {:error, _} -> :failed
      end

    {:noreply,
     assign(socket,
       details: details,
       page_title: if(is_map(details), do: details.title, else: "Version")
     )}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("acq-want", params, socket) do
    {album_type, album_id} = socket.assigns.album

    {:ok, wanted} =
      Wanting.want(socket.assigns.current_scope, %{
        artist_id: socket.assigns.artist.id,
        source: if(album_type == "release-group", do: "musicbrainz", else: "discogs"),
        item_type: album_type,
        item_id: album_id,
        title: params["title"],
        year: nil,
        edition_type: if(socket.assigns.source == "discogs", do: "release", else: "mb-release"),
        edition_id: socket.assigns.version_id,
        edition_title: params["edition_title"]
      })

    {:noreply,
     socket
     |> put_flash(:info, "Wanted: searching for #{wanted.title}.")
     |> assign(:wanted, Wanting.for_artist(socket.assigns.artist.id))}
  end

  def handle_event("acq-unwant", %{"wanted" => id}, socket) do
    :ok = Wanting.unwant(socket.assigns.current_scope, id)

    {:noreply,
     socket
     |> put_flash(:info, "No longer Wanted.")
     |> assign(:wanted, Wanting.for_artist(socket.assigns.artist.id))}
  end

  @impl true
  def render(assigns) do
    {type, item} = assigns.album

    assigns =
      assign(assigns,
        album_path: ~p"/artists/#{assigns.artist.id}/albums/#{type}/#{item}",
        wanted_entry:
          Enum.find_value(assigns.wanted, fn {{_t, _i, edition}, w} ->
            edition == assigns.version_id && w
          end)
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.link
        navigate={@album_path}
        class="inline-flex items-center gap-1 text-sm text-muted hover:text-base-content"
      >
        <.icon name="hero-chevron-left-mini" class="size-4" /> The album
      </.link>

      <div :if={@details == :loading} id="version-loading" class="space-y-3">
        <div class="skeleton h-40 w-full rounded-3xl" />
        <div :for={_ <- 1..4} class="skeleton h-5 w-full" />
      </div>
      <.empty :if={@details == :failed} id="version-failed">
        Couldn't fetch this version from {Cantella.Editions.source_name(@source)}.
      </.empty>

      <div :if={is_map(@details)} class="space-y-4">
        <section
          id="version-hero"
          class="animate-rise relative isolate z-10 rounded-3xl border border-base-300 bg-base-200/60 p-6 sm:p-8"
        >
          <.source_icons
            discogs={@source == "discogs" && "https://www.discogs.com/release/#{@version_id}"}
            musicbrainz={@source == "musicbrainz" && "https://musicbrainz.org/release/#{@version_id}"}
            class="absolute top-5 right-5"
          />
          <div class="flex flex-col gap-6 sm:flex-row sm:items-end">
            <div class="size-40 shrink-0 overflow-hidden rounded-2xl bg-base-300 shadow-xl">
              <img
                :if={@details.thumb}
                src={@details.thumb}
                alt={@details.title}
                referrerpolicy="no-referrer"
                class="size-full object-cover"
              />
              <div
                :if={!@details.thumb}
                class="grid size-full place-items-center text-base-content/30"
              >
                <.icon name="hero-musical-note" class="size-1/3" />
              </div>
            </div>
            <div class="min-w-0 flex-1 space-y-2">
              <p class="text-xs font-semibold uppercase tracking-wider text-muted">Version</p>
              <h1 class="text-3xl font-semibold leading-tight tracking-tight">{@details.title}</h1>
              <p class="text-subtle">
                {@details.artists}
                <span :if={@details.released || @details.year} class="text-muted">
                  · {@details.released || @details.year}
                </span>
                <span :if={@details.country} class="text-muted">· {@details.country}</span>
              </p>
              <span
                :if={@copies != []}
                id="version-collected"
                class="badge badge-success badge-soft gap-1"
              >
                <.icon name="hero-check-mini" class="size-3.5" /> On your shelf
              </span>
            </div>
            <.want_button
              :if={@can_search}
              id="version-want"
              item={
                %{
                  item_type: elem(@album, 0),
                  discogs_id: elem(@album, 1),
                  title: @details.title,
                  year: nil
                }
              }
              wanted={@wanted_entry}
              edition={{if(@source == "discogs", do: "release", else: "mb-release"), @version_id}}
              edition_title={Enum.join(@details.formats, " / ")}
              class="btn-sm"
            />
          </div>
        </section>

        <div class="grid items-start gap-4 lg:grid-cols-[1fr_20rem]">
          <section id="version-tracks" class="panel space-y-2">
            <h2 class="font-semibold">Tracks</h2>
            <.empty :if={@details.tracks == []} id="version-tracks-none">
              No tracklist for this version.
            </.empty>
            <ol :if={@details.tracks != []} class="row-list">
              <li :for={track <- @details.tracks} class="flex items-center gap-3 px-3 py-2 text-sm">
                <span class="w-8 shrink-0 text-right tabular-nums text-faint">
                  {track["position"]}
                </span>
                <span class="min-w-0 flex-1 truncate">{track["title"]}</span>
                <span class="w-12 shrink-0 text-right tabular-nums text-muted">
                  {CantellaWeb.Format.duration(track["length_ms"])}
                </span>
              </li>
            </ol>
          </section>

          <div class="space-y-4">
            <.panel id="version-details" title="Details">
              <.facts>
                <:fact :if={@details.labels != []} label="Label">
                  {Enum.join(@details.labels, " · ")}
                </:fact>
                <:fact :if={@details.formats != []} label="Format">
                  {Enum.join(@details.formats, " + ")}
                </:fact>
                <:fact :if={@details.country} label="Country">{@details.country}</:fact>
                <:fact :if={@details.released || @details.year} label="Released">
                  {@details.released || @details.year}
                </:fact>
                <:fact :if={@details.barcode} label="Barcode">{@details.barcode}</:fact>
              </.facts>
              <details :if={@details.notes} id="version-notes" class="pt-2 text-xs">
                <summary class="cursor-pointer text-muted hover:text-base-content">Notes</summary>
                <p class="whitespace-pre-line pt-2 text-muted">{@details.notes}</p>
              </details>
            </.panel>

            <.panel :if={@copies != []} id="version-copies" title="Your copies">
              <ul class="space-y-2 text-sm">
                <li :for={copy <- @copies} class="flex items-center gap-3">
                  <.media_icons media={Collection.media(copy)} />
                  <div class="min-w-0">
                    <p :if={copy.folders != []} class="text-xs text-muted">
                      In {Enum.join(copy.folders, ", ")}
                    </p>
                    <p :if={copy.notes} class="text-xs">{copy.notes}</p>
                  </div>
                </li>
              </ul>
            </.panel>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
