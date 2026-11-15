defmodule SongOrbitWeb.Catalogue.ReleasesLive do
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.CatalogueComponents

  alias SongOrbit.Catalogue

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: SongOrbit.Catalogue.Grouping.subscribe()
    {:ok, assign(socket, :page_title, "Releases")}
  end

  @impl true
  def handle_params(params, _uri, socket), do: {:noreply, load(socket, page_param(params))}

  @impl true
  def handle_info({:release_groups, :changed}, socket),
    do: {:noreply, load(socket, socket.assigns.page)}

  defp load(socket, page) do
    {:ok, result} = Catalogue.list_release_groups(socket.assigns.current_scope, page: page)
    {:ok, %{releases: releases}} = Catalogue.stats(socket.assigns.current_scope)
    socket |> assign(result) |> assign(:releases, releases)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Releases
        <:subtitle>{ngettext("1 Release", "%{count} Releases", @releases)}</:subtitle>
      </.header>

      <p :if={@total == 0} id="releases-empty" class="text-sm text-base-content/70">
        No Releases yet. They're built from your files' tags after each Scan.
      </p>

      <.cover_grid id="releases">
        <.release_group_card :for={entry <- @entries} entry={entry} />
      </.cover_grid>

      <.pagination page={@page} total_pages={@total_pages} path={&~p"/releases?#{[page: &1]}"} />
    </Layouts.app>
    """
  end
end
