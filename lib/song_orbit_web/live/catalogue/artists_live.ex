defmodule SongOrbitWeb.Catalogue.ArtistsLive do
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.CatalogueComponents

  alias SongOrbit.Catalogue

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, :page_title, "Artists")}

  @impl true
  def handle_params(params, _uri, socket) do
    {:ok, result} =
      Catalogue.list_artists(socket.assigns.current_scope, page: page_param(params))

    {:noreply, assign(socket, result)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Artists
        <:subtitle>{ngettext("1 Artist", "%{count} Artists", @total)}</:subtitle>
      </.header>

      <p :if={@total == 0} id="artists-empty" class="text-sm text-base-content/70">
        No Artists yet. They're built from your files' tags after each Scan.
      </p>

      <.cover_grid id="artists">
        <.link
          :for={%{artist: artist, releases: releases, artwork_hash: hash} <- @entries}
          navigate={~p"/artists/#{artist.id}"}
          class="group block min-w-0"
        >
          <.cover hash={hash} alt={artist.name} class="rounded-full" />
          <p class="mt-2 truncate text-center text-sm font-medium group-hover:underline">
            {artist.name}
          </p>
          <p class="text-center text-xs text-base-content/60">
            {if releases > 0,
              do: ngettext("1 Release", "%{count} Releases", releases),
              else: "Appears on Releases"}
          </p>
        </.link>
      </.cover_grid>

      <.pagination page={@page} total_pages={@total_pages} path={&~p"/artists?#{[page: &1]}"} />
    </Layouts.app>
    """
  end
end
