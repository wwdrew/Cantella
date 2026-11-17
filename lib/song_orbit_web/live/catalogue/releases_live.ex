defmodule SongOrbitWeb.Catalogue.ReleasesLive do
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.CatalogueComponents

  alias SongOrbit.Catalogue

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: SongOrbit.Catalogue.Grouping.subscribe()
    {:ok, assign(socket, page_title: "Releases", selecting: false, selected: MapSet.new())}
  end

  @impl true
  def handle_params(params, _uri, socket), do: {:noreply, load(socket, page_param(params))}

  @impl true
  def handle_info({:release_groups, :changed}, socket),
    do: {:noreply, load(socket, socket.assigns.page)}

  @impl true
  def handle_event("select-mode", _params, socket),
    do: {:noreply, assign(socket, selecting: !socket.assigns.selecting, selected: MapSet.new())}

  # A Release Group selects every edition in it.
  def handle_event("select", %{"ids" => ids}, socket) do
    ids = String.split(ids, ",")
    selected = socket.assigns.selected

    selected =
      if Enum.all?(ids, &MapSet.member?(selected, &1)),
        do: Enum.reduce(ids, selected, &MapSet.delete(&2, &1)),
        else: Enum.reduce(ids, selected, &MapSet.put(&2, &1))

    {:noreply, assign(socket, :selected, selected)}
  end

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
        <:actions :if={SongOrbit.Authorization.can?(@current_scope, :edit_library) and @total > 0}>
          <.link
            :if={@selecting and MapSet.size(@selected) > 0}
            id="releases-convert"
            navigate={~p"/releases/convert?#{[ids: Enum.join(@selected, ",")]}"}
            class="btn btn-sm btn-primary"
          >
            Convert {ngettext("1 Release", "%{count} Releases", MapSet.size(@selected))}…
          </.link>
          <button id="releases-select" phx-click="select-mode" class="btn btn-sm btn-ghost">
            {if @selecting, do: "Done", else: "Select"}
          </button>
        </:actions>
      </.header>

      <p :if={@total == 0} id="releases-empty" class="text-sm text-base-content/70">
        No Releases yet. They're built from your files' tags after each Scan.
      </p>

      <.cover_grid id="releases">
        <div :for={entry <- @entries} class="min-w-0">
          <label
            :if={@selecting}
            class="mb-1 flex cursor-pointer items-center gap-2 text-xs text-base-content/70"
          >
            <input
              type="checkbox"
              id={"select-#{hd(entry.releases).id}"}
              class="checkbox checkbox-xs"
              phx-click="select"
              phx-value-ids={Enum.map_join(entry.releases, ",", & &1.id)}
              checked={Enum.all?(entry.releases, &MapSet.member?(@selected, &1.id))}
            /> Select
          </label>
          <.release_group_card entry={entry} />
        </div>
      </.cover_grid>

      <.pagination page={@page} total_pages={@total_pages} path={&~p"/releases?#{[page: &1]}"} />
    </Layouts.app>
    """
  end
end
