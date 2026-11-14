defmodule SongOrbitWeb.Catalogue.SearchLive do
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.CatalogueComponents

  alias SongOrbit.Catalogue

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, :page_title, "Search")}

  @impl true
  def handle_params(params, _uri, socket) do
    q = params["q"] || ""
    {:ok, results} = Catalogue.search(socket.assigns.current_scope, q)
    {:noreply, socket |> assign(:q, q) |> assign(:results, results)}
  end

  @impl true
  def handle_event("search", %{"q" => q}, socket) do
    {:noreply, push_patch(socket, to: ~p"/search?#{[q: q]}", replace: true)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <form id="search-form" phx-change="search" phx-submit="search" class="w-full">
        <label class="input input-lg w-full">
          <.icon name="hero-magnifying-glass" class="size-5 opacity-60" />
          <input
            type="search"
            name="q"
            value={@q}
            placeholder="Artists, releases, tracks…"
            phx-debounce="200"
            autofocus
            class="grow"
          />
        </label>
      </form>

      <p
        :if={String.length(String.trim(@q)) >= 2 && nothing?(@results)}
        id="no-results"
        class="text-sm text-base-content/70"
      >
        Nothing matches “{@q}”.
      </p>

      <section :if={@results.artists != []} id="artist-results" class="space-y-2">
        <h2 class="font-semibold">Artists</h2>
        <ul class="flex flex-wrap gap-2">
          <li :for={artist <- @results.artists}>
            <.link navigate={~p"/artists/#{artist.id}"} class="btn btn-sm">{artist.name}</.link>
          </li>
        </ul>
      </section>

      <section :if={@results.releases != []} id="release-results" class="space-y-3">
        <h2 class="font-semibold">Releases</h2>
        <.cover_grid id="release-results-grid">
          <.release_card :for={release <- @results.releases} release={release} />
        </.cover_grid>
      </section>

      <section :if={@results.tracks != []} id="track-results" class="space-y-2">
        <h2 class="font-semibold">Tracks</h2>
        <ul class="divide-y divide-base-300 rounded-box border border-base-300">
          <li :for={track <- @results.tracks}>
            <.link
              navigate={~p"/releases/#{track.release_id}"}
              class="block px-4 py-2 text-sm hover:bg-base-200"
            >
              <span class="font-medium">{track.title}</span>
              <span class="text-base-content/60">
                · {artist_name(track.artist)} · {track.release.title}
              </span>
            </.link>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  defp nothing?(results), do: Enum.all?(Map.values(results), &(&1 == []))
end
