defmodule CantellaWeb.Catalogue.ReleasesLive do
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents

  alias Cantella.Catalogue
  alias Cantella.Catalogue.Completeness

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Cantella.Catalogue.Grouping.subscribe()
    {:ok, assign(socket, page_title: "Releases", selecting: false, selected: MapSet.new())}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    # From Metadata → Completeness: the Releases missing a field, or
    # whose files hold it differently.
    filter =
      Enum.find_value([missing: params["missing"], mixed: params["mixed"]], fn
        {which, field} when is_binary(field) ->
          if field in Completeness.field_names(), do: {which, field}

        _ ->
          nil
      end)

    {:noreply, socket |> assign(:filter, filter) |> load(page_param(params))}
  end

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

  defp load(%{assigns: %{filter: {which, field}}} = socket, page) do
    scope = socket.assigns.current_scope
    {:ok, ids} = Completeness.release_ids(scope, which, field)
    {:ok, result} = Catalogue.list_releases(scope, page: page, ids: ids)
    socket |> assign(result) |> assign(:releases, result.total)
  end

  defp load(socket, page) do
    {:ok, result} = Catalogue.list_release_groups(socket.assigns.current_scope, page: page)
    {:ok, %{releases: releases}} = Catalogue.stats(socket.assigns.current_scope)
    socket |> assign(result) |> assign(:releases, releases)
  end

  defp filter_title({:missing, "musicbrainz"}), do: "Releases with no MusicBrainz release"
  defp filter_title({:missing, "discogs"}), do: "Releases with no Discogs release"

  defp filter_title({:missing, field}) when field in ~w(title artist track),
    do: "Releases with Tracks missing a #{Cantella.Tagging.label(String.to_existing_atom(field))}"

  defp filter_title({:missing, field}),
    do: "Releases with no #{Cantella.Tagging.label(String.to_existing_atom(field))}"

  defp filter_title({:mixed, field}),
    do: "Releases whose files differ on #{Cantella.Tagging.label(String.to_existing_atom(field))}"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header :if={@filter}>
        {filter_title(@filter)}
        <:subtitle>{ngettext("1 Release", "%{count} Releases", @releases)}</:subtitle>
        <:actions>
          <.link navigate={~p"/metadata"} class="btn btn-ghost btn-sm">Back to Metadata</.link>
          <.link id="releases-clear-filter" patch={~p"/releases"} class="btn btn-ghost btn-sm">
            All Releases
          </.link>
        </:actions>
      </.header>

      <.cover_grid :if={@filter} id="filtered-releases">
        <.release_card :for={release <- @entries} release={release} />
      </.cover_grid>

      <.pagination
        :if={@filter}
        page={@page}
        total_pages={@total_pages}
        path={&~p"/releases?#{[{elem(@filter, 0), elem(@filter, 1)}, page: &1]}"}
      />

      <.header :if={!@filter} eyebrow="Browse" icon="hero-rectangle-stack">
        Releases
        <:subtitle>{ngettext("1 Release", "%{count} Releases", @releases)}</:subtitle>
        <:actions :if={Cantella.Authorization.can?(@current_scope, :edit_library) and @total > 0}>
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

      <p :if={!@filter and @total == 0} id="releases-empty" class="text-sm text-subtle">
        No Releases yet. They're built from your files' tags after each Scan.
      </p>

      <.cover_grid :if={!@filter} id="releases">
        <div :for={entry <- @entries} class="min-w-0">
          <label
            :if={@selecting}
            class="mb-1 flex cursor-pointer items-center gap-2 text-xs text-subtle"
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

      <.pagination
        :if={!@filter}
        page={@page}
        total_pages={@total_pages}
        path={&~p"/releases?#{[page: &1]}"}
      />
    </Layouts.app>
    """
  end
end
