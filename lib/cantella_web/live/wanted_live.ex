defmodule CantellaWeb.WantedLive do
  @moduledoc """
  Wanted → Missing (#121): everything Cantella should download and
  doesn't hold yet, as Lidarr's Wanted page. Each searches by itself;
  Search asks again now, Manual search shows the results to pick from.
  Cutoff Unmet (#124): albums held below their cutoff, still searched
  for something better.
  """
  use CantellaWeb, :live_view

  alias Cantella.{Acquisition, Authorization}
  alias Cantella.Acquisition.Wanting
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Acquisition.subscribe()

    {:ok,
     socket
     |> assign(
       page_title: "Wanted",
       can_edit: Authorization.can?(socket.assigns.current_scope, :edit_library),
       configured: Acquisition.configured?(),
       tab: :missing,
       wanted: []
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab = if params["tab"] == "cutoff", do: :cutoff, else: :missing
    {:noreply, socket |> assign(:tab, tab) |> load()}
  end

  defp load(%{assigns: %{tab: :cutoff}} = socket) do
    {:ok, wanted} = Cantella.Acquisition.Upgrades.cutoff_unmet(socket.assigns.current_scope)
    assign(socket, :wanted, wanted)
  end

  defp load(socket) do
    {:ok, wanted} = Wanting.missing(socket.assigns.current_scope)
    assign(socket, :wanted, wanted)
  end

  @impl true
  def handle_info({:acquisition, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("search", %{"id" => id}, socket) do
    case Wanting.search(socket.assigns.current_scope, id) do
      {:ok, wanted} ->
        {:noreply, put_flash(socket, :info, "Searching for #{wanted.title}.")}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Only Editors can search.")}

      {:error, :not_found} ->
        {:noreply, socket |> put_flash(:error, "That's no longer Wanted.") |> load()}
    end
  end

  def handle_event("search-all", _params, socket) do
    {:ok, n} = Wanting.search_all(socket.assigns.current_scope)

    {:noreply,
     put_flash(socket, :info, "Searching for #{ngettext("1 album", "%{count} albums", n)}.")}
  end

  def handle_event("unwant", %{"id" => id}, socket) do
    :ok = Wanting.unwant(socket.assigns.current_scope, id)
    {:noreply, socket |> put_flash(:info, "No longer Wanted.") |> load()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Discover" icon="hero-star">
        Wanted
        <:subtitle>
          What Cantella downloads by itself: it searches when something's Wanted, and reads the
          indexers' feeds every 15 minutes for it.
        </:subtitle>
        <:actions>
          <.link
            :if={@can_edit}
            navigate={~p"/wanted/add"}
            id="add-artist"
            class="btn btn-sm btn-primary"
          >
            <.icon name="hero-plus" class="size-4" /> Add Artist
          </.link>
          <button
            :if={@can_edit and @wanted != [] and @configured}
            id="search-all"
            phx-click="search-all"
            class="btn btn-sm"
          >
            Search all missing
          </button>
        </:actions>
      </.header>

      <.tabs>
        <:tab
          :for={{tab, label} <- [missing: "Missing", cutoff: "Cutoff Unmet"]}
          id={"tab-#{tab}"}
          patch={if tab == :missing, do: ~p"/wanted", else: ~p"/wanted?tab=cutoff"}
          active={@tab == tab}
        >
          {label}
        </:tab>
      </.tabs>

      <.empty :if={@wanted == [] and @tab == :missing} id="wanted-empty">
        Nothing's Wanted. Want an album from its artist's Discography, or have an artist's albums
        Wanted for you on their page.
      </.empty>
      <.empty :if={@wanted == [] and @tab == :cutoff} id="cutoff-empty">
        Everything Wanted is held at its cutoff. An album you have below it can be Wanted for an
        upgrade from its page.
      </.empty>

      <ul
        :if={@wanted != []}
        id="wanted"
        class="row-list"
      >
        <li
          :for={wanted <- @wanted}
          id={"wanted-#{wanted.id}"}
          class="flex flex-wrap items-center gap-3 px-4 py-3"
        >
          <div class="min-w-0 flex-1">
            <p>
              <.link
                navigate={~p"/artists/#{wanted.artist.id}"}
                class="text-subtle hover:underline"
              >
                {wanted.artist.name}
              </.link>
              – <span class="font-medium">{wanted.title}</span>
              <span :if={wanted.year} class="text-muted">({wanted.year})</span>
            </p>
            <p :if={wanted.edition_title} class="text-xs text-subtle">
              This edition: {wanted.edition_title}
            </p>
            <p :if={wanted.release_id} class="wanted-held text-xs text-subtle">
              Held as <.link
                :if={wanted.release}
                navigate={~p"/releases/#{wanted.release_id}"}
                class="link"
              >
                {Cantella.Acquisition.Rules.quality_name(wanted.held_quality || "unknown")}
              </.link>, below the cutoff, so something better is still looked for
            </p>
            <p class="wanted-result text-xs text-muted">
              <%= if wanted.searched_at do %>
                {wanted.last_result} · {Format.datetime(wanted.searched_at)}
              <% else %>
                Not searched yet
              <% end %>
            </p>
          </div>
          <div :if={@can_edit} class="flex gap-1">
            <button
              phx-click="search"
              phx-value-id={wanted.id}
              class="btn btn-xs"
              disabled={!@configured}
            >
              Search
            </button>
            <.link navigate={search_path(wanted)} class="btn btn-xs btn-ghost">Manual search</.link>
            <button
              phx-click="unwant"
              phx-value-id={wanted.id}
              class="btn btn-xs btn-ghost text-error"
            >
              Unwant
            </button>
          </div>
        </li>
      </ul>
    </Layouts.app>
    """
  end

  defp search_path(wanted) do
    params =
      %{
        "artist" => wanted.artist_id,
        "source" => wanted.source,
        "type" => wanted.item_type,
        "id" => wanted.item_id,
        "title" => wanted.title,
        "edition_type" => wanted.edition_type,
        "edition_id" => wanted.edition_id,
        "edition_title" => wanted.edition_title
      }
      |> Map.reject(fn {_k, v} -> is_nil(v) end)

    ~p"/downloads/search?#{params}"
  end
end
