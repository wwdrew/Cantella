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
    # Nothing already in the library is listed, however it got there.
    if connected?(socket) do
      Acquisition.subscribe()
      # Bookkeeping that writes, so only for those who may edit.
      if Authorization.can?(socket.assigns.current_scope, :edit_library),
        do: :ok = Wanting.settle()
    end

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

  def handle_event("search-artist", %{"id" => artist_id}, socket) do
    entries = Enum.filter(socket.assigns.wanted, &(&1.artist_id == artist_id))
    {:ok, n} = Wanting.search_entries(socket.assigns.current_scope, entries)

    {:noreply,
     put_flash(socket, :info, "Searching for #{ngettext("1 album", "%{count} albums", n)}.")}
  end

  def handle_event("unwant", %{"id" => id}, socket) do
    :ok = Wanting.unwant(socket.assigns.current_scope, id)
    {:noreply, socket |> put_flash(:info, "No longer Wanted.") |> load()}
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :by_artist, by_artist(assigns.wanted))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Discover" icon="hero-star">
        Wanted
        <:meta :if={@wanted != []}>
          {ngettext("1 album", "%{count} albums", length(@wanted))} by {ngettext(
            "1 artist",
            "%{count} artists",
            length(@by_artist)
          )}
        </:meta>
        <:hint>
          What Cantella downloads by itself: it searches when something's Wanted, and reads the
          indexers' feeds every 15 minutes for it.
        </:hint>
        <:actions>
          <button
            :if={@can_edit and @wanted != []}
            id="search-all"
            phx-click={@configured && "search-all"}
            aria-disabled={to_string(!@configured)}
            title={!@configured && "Disabled until a downloader is configured"}
            class={["btn btn-sm btn-primary", !@configured && "cursor-not-allowed opacity-50"]}
          >
            <.icon name="hero-magnifying-glass" class="size-4" /> Find all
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
        Nothing's Wanted.
      </.empty>
      <.empty :if={@wanted == [] and @tab == :cutoff} id="cutoff-empty">
        Nothing below its cutoff.
      </.empty>

      <div :if={length(@by_artist) > 1} class="flex justify-end gap-3 text-xs text-muted">
        <button
          type="button"
          id="wanted-expand"
          phx-click={JS.set_attribute({"open", ""}, to: "#wanted details")}
          class="hover:text-base-content"
        >
          Expand all
        </button>
        <button
          type="button"
          id="wanted-collapse"
          phx-click={JS.remove_attribute("open", to: "#wanted details")}
          class="hover:text-base-content"
        >
          Collapse all
        </button>
      </div>

      <div :if={@wanted != []} id="wanted" class="space-y-2">
        <details
          :for={{artist, items} <- @by_artist}
          id={"wanted-artist-#{artist.id}"}
          open={length(@by_artist) == 1}
          phx-mounted={JS.ignore_attributes(["open"])}
          class="group rounded-box border border-base-300 bg-base-200/30"
        >
          <summary class="flex cursor-pointer list-none items-center gap-3 px-4 py-3 [&::-webkit-details-marker]:hidden">
            <.icon
              name="hero-chevron-right-mini"
              class="size-4 shrink-0 text-faint transition-transform group-open:rotate-90"
            />
            <span class="min-w-0 flex-1 truncate font-medium">{artist.name}</span>
            <span class="badge badge-ghost badge-sm">
              {ngettext("1 album", "%{count} albums", length(items))}
            </span>
            <button
              :if={@can_edit}
              type="button"
              id={"search-artist-#{artist.id}"}
              phx-click={@configured && "search-artist"}
              phx-value-id={artist.id}
              aria-disabled={to_string(!@configured)}
              title={!@configured && "Disabled until a downloader is configured"}
              class={[
                "btn btn-xs btn-primary btn-soft",
                !@configured && "cursor-not-allowed opacity-50"
              ]}
            >
              <.icon name="hero-magnifying-glass" class="size-3.5" /> Find
            </button>
          </summary>
          <ul class="divide-y divide-base-300 border-t border-base-300">
            <li
              :for={wanted <- items}
              id={"wanted-#{wanted.id}"}
              class="flex flex-wrap items-center gap-3 px-4 py-3"
            >
              <div class="min-w-0 flex-1">
                <p>
                  <span class="font-medium">{wanted.title}</span>
                  <span :if={wanted.year} class="text-muted">({wanted.year})</span>
                </p>
                <p :if={wanted.edition_title} class="text-xs text-subtle">
                  This edition: {wanted.edition_title}
                </p>
                <p
                  :if={wanted.release_id && Cantella.Acquisition.Upgrades.completing?(wanted)}
                  class="wanted-held text-xs text-subtle"
                >
                  Tracks are missing from <.link
                    :if={wanted.release}
                    navigate={~p"/releases/#{wanted.release_id}"}
                    class="link"
                  >
                    your copy
                  </.link>, so a complete one is looked for. It's imported beside yours.
                </p>
                <p
                  :if={wanted.release_id && !Cantella.Acquisition.Upgrades.completing?(wanted)}
                  class="wanted-held text-xs text-subtle"
                >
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
                  phx-click={@configured && "search"}
                  phx-value-id={wanted.id}
                  class={["btn btn-xs", !@configured && "cursor-not-allowed opacity-50"]}
                  aria-disabled={to_string(!@configured)}
                  title={!@configured && "Disabled until a downloader is configured"}
                >
                  Search
                </button>
                <.link navigate={search_path(wanted)} class="btn btn-xs btn-ghost">
                  Manual search
                </.link>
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
          <div class="border-t border-base-300 px-4 py-2 text-xs">
            <.link navigate={~p"/artists/#{artist.id}"} class="link text-muted">
              Open {artist.name}
            </.link>
          </div>
        </details>
      </div>
    </Layouts.app>
    """
  end

  # The Wanted albums under each artist, artists in name order.
  defp by_artist(wanted) do
    wanted
    |> Enum.group_by(& &1.artist)
    |> Enum.sort_by(fn {artist, _} -> String.downcase(artist.name) end)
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
