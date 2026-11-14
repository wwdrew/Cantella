defmodule SongOrbitWeb.Catalogue.ReleasesLive do
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.CatalogueComponents

  alias SongOrbit.Catalogue

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, :page_title, "Releases")}

  @impl true
  def handle_params(params, _uri, socket) do
    {:ok, result} =
      Catalogue.list_releases(socket.assigns.current_scope, page: page_param(params))

    {:noreply, assign(socket, result)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Releases
        <:subtitle>{ngettext("1 Release", "%{count} Releases", @total)}</:subtitle>
      </.header>

      <p :if={@total == 0} id="releases-empty" class="text-sm text-base-content/70">
        No Releases yet. They're built from your files' tags after each Scan.
      </p>

      <.cover_grid id="releases">
        <.release_card :for={release <- @entries} release={release} />
      </.cover_grid>

      <.pagination page={@page} total_pages={@total_pages} path={&~p"/releases?#{[page: &1]}"} />
    </Layouts.app>
    """
  end
end
