defmodule CantellaWeb.AddArtistLive do
  @moduledoc """
  Artists → Add Artist (#122), as Lidarr's: find an artist on Discogs and
  MusicBrainz by name, choose what of theirs is Wanted, and add them.
  Their Discography is fetched, and what's chosen is searched for as
  it arrives.
  """
  use CantellaWeb, :live_view

  alias Cantella.Acquisition.AddArtist

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(params, _session, socket) do
    socket =
      assign(socket,
        page_title: "Add Artist",
        name: params["name"] || "",
        found: nil,
        searching: false,
        mode: "all"
      )

    {:ok, if(connected?(socket) and socket.assigns.name != "", do: search(socket), else: socket)}
  end

  defp search(socket) do
    scope = socket.assigns.current_scope
    name = socket.assigns.name

    socket
    |> assign(searching: true)
    |> start_async(:search, fn -> AddArtist.search(scope, name) end)
  end

  @impl true
  def handle_event("search", %{"name" => name}, socket),
    do: {:noreply, socket |> assign(name: name, found: nil) |> search()}

  def handle_event("mode", %{"mode" => mode}, socket), do: {:noreply, assign(socket, :mode, mode)}

  def handle_event("add", %{"source" => source, "id" => id, "name" => name}, socket) do
    case AddArtist.add(
           socket.assigns.current_scope,
           %{source: source, id: id, name: name},
           socket.assigns.mode
         ) do
      {:ok, artist} ->
        {:noreply,
         socket
         |> put_flash(:info, "Added #{artist.name}. Their Discography is on its way.")
         |> push_navigate(to: ~p"/artists/#{artist.id}")}

      _ ->
        {:noreply, put_flash(socket, :error, "That artist couldn't be added.")}
    end
  end

  @impl true
  def handle_async(:search, {:ok, {:ok, found}}, socket),
    do: {:noreply, assign(socket, found: found, searching: false)}

  def handle_async(:search, _result, socket),
    do:
      {:noreply,
       socket |> assign(searching: false) |> put_flash(:error, "The search didn't finish.")}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        Add Artist
        <:hint>
          Find an artist you have nothing by yet, and choose what of theirs is Wanted.
        </:hint>
        <:actions>
          <.link navigate={~p"/artists"} class="btn btn-sm btn-ghost">Artists</.link>
        </:actions>
      </.header>

      <.form
        for={%{}}
        id="add-artist-search"
        phx-submit="search"
        class="flex flex-wrap items-center gap-2"
      >
        <input
          type="search"
          name="name"
          value={@name}
          placeholder="An artist's name, e.g. Leprous"
          class="input input-sm w-80"
          phx-mounted={JS.focus()}
        />
        <button class="btn btn-sm btn-primary" disabled={@searching}>
          <span :if={@searching} class="loading loading-spinner loading-xs" /> Search
        </button>
      </.form>

      <form id="add-artist-mode" phx-change="mode" class="mt-3 flex items-center gap-2 text-sm">
        <label for="add-mode">Then want</label>
        <select id="add-mode" name="mode" class="select select-sm w-auto">
          {Phoenix.HTML.Form.options_for_select(
            [
              {"every missing album", "all"},
              {"new releases from now on", "future"},
              {"the latest album", "latest"},
              {"nothing yet, I'll choose", "none"}
            ],
            @mode
          )}
        </select>
        <.info>Of the kinds the Metadata Profile counts.</.info>
      </form>

      <div :if={@found} class="mt-6 grid gap-6 md:grid-cols-2">
        <section
          :for={{source, title} <- [discogs: "Discogs", musicbrainz: "MusicBrainz"]}
          id={"found-#{source}"}
        >
          <h2 class="mb-2 font-semibold">{title}</h2>
          <p :if={@found[source] == []} class="text-sm text-muted">
            {nothing_found(@found.problems[source], title)}
          </p>
          <ul class="row-list">
            <li
              :for={entry <- @found[source]}
              id={"found-#{source}-#{entry.id}"}
              class="flex items-center gap-3 px-3 py-2"
            >
              <img
                :if={entry.image}
                src={entry.image}
                alt=""
                referrerpolicy="no-referrer"
                class="size-10 rounded object-cover"
              />
              <div class="min-w-0 flex-1">
                <p class="font-medium">{entry.name}</p>
                <p :if={entry.detail} class="truncate text-xs text-muted">{entry.detail}</p>
              </div>
              <.link
                :if={entry.artist_id}
                navigate={~p"/artists/#{entry.artist_id}"}
                class="btn btn-xs btn-ghost"
              >
                In your library
              </.link>
              <button
                :if={!entry.artist_id}
                phx-click="add"
                phx-value-source={entry.source}
                phx-value-id={entry.id}
                phx-value-name={entry.name}
                class="btn btn-xs btn-primary"
              >
                Add
              </button>
            </li>
          </ul>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp nothing_found(:not_connected, title), do: "#{title} isn't connected."
  defp nothing_found(:unavailable, title), do: "#{title} didn't answer. Try again in a moment."
  defp nothing_found(nil, _title), do: "No match."
end
