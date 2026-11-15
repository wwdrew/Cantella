defmodule SongOrbitWeb.Catalogue.ArtistLive do
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.CatalogueComponents
  import SongOrbitWeb.DiscogsComponents

  alias SongOrbit.{Authorization, Catalogue, Discogs}

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Catalogue.get_artist(socket.assigns.current_scope, id) do
      {:ok, result} ->
        if connected?(socket) do
          SongOrbit.Tagging.subscribe_artist(result.artist.id)
          Discogs.subscribe()
        end

        {:ok,
         socket
         |> assign(:page_title, result.artist.name)
         |> assign(:can_edit, Authorization.can?(socket.assigns.current_scope, :edit_library))
         |> assign(result)
         |> load_discogs()}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That Artist isn't in the catalogue.")
         |> push_navigate(to: ~p"/artists")}
    end
  end

  defp load_discogs(socket) do
    id = socket.assigns.artist.id

    assign(socket,
      discogs_configured: Discogs.configured?(),
      discogs_link: Discogs.linked("artist", id),
      discogs_conflict: Discogs.conflict("artist", id),
      discogs_search: Discogs.search_for(id)
    )
  end

  @impl true
  def handle_event("discogs-confirm", %{"id" => id}, socket),
    do:
      discogs_result(
        socket,
        Discogs.confirm(socket.assigns.current_scope, id),
        "Linked to Discogs."
      )

  def handle_event("discogs-dismiss", _params, socket) do
    result = Discogs.dismiss(socket.assigns.current_scope, socket.assigns.artist.id)
    discogs_result(socket, result, "None of these, then. They won't be suggested again.")
  end

  def handle_event("discogs-search", %{"query" => query}, socket) do
    result = Discogs.search_again(socket.assigns.current_scope, socket.assigns.artist.id, query)
    discogs_result(socket, result, "Searching Discogs.")
  end

  def handle_event("discogs-add", %{"url" => url}, socket) do
    result = Discogs.add_artist_link(socket.assigns.current_scope, socket.assigns.artist.id, url)
    discogs_result(socket, result, "Linked to Discogs.")
  end

  def handle_event(event, params, socket) do
    {kind, message} = handle_discogs_event(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load_discogs()}
  end

  defp discogs_result(socket, result, message) do
    case result do
      error when error in [{:error, :unauthorized}, {:error, :not_found}] ->
        {:noreply, socket |> put_flash(:error, "That didn't work. Try again.") |> load_discogs()}

      {:error, message} ->
        {:noreply, socket |> put_flash(:error, message) |> load_discogs()}

      _ok ->
        {:noreply, socket |> put_flash(:info, message) |> load_discogs()}
    end
  end

  @impl true
  def handle_info({:discogs, :changed}, socket), do: {:noreply, load_discogs(socket)}

  # An Artist edit renames this Artist in place, or merges it into one
  # that already had the new name.
  def handle_info({:tag_change, change}, socket) do
    case Catalogue.get_artist(socket.assigns.current_scope, socket.assigns.artist.id) do
      {:ok, result} ->
        {:noreply, socket |> assign(:page_title, result.artist.name) |> assign(result)}

      {:error, _} ->
        name = change.details["name"]

        merged =
          name && SongOrbit.Repo.get_by(SongOrbit.Catalogue.Artist, name_key: Catalogue.key(name))

        {:noreply,
         push_navigate(socket, to: if(merged, do: ~p"/artists/#{merged.id}", else: ~p"/artists"))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        {@artist.name}
        <:subtitle>
          {ngettext("1 Release", "%{count} Releases", length(@releases))}
          <span :if={@appears_on != []}>
            · appears on {ngettext("1 other", "%{count} others", length(@appears_on))}
          </span>
        </:subtitle>
        <:actions :if={@can_edit}>
          <.link navigate={~p"/artists/#{@artist.id}/edit"} id="rename-artist" class="btn btn-sm">
            <.icon name="hero-pencil-square" class="size-4" /> Rename…
          </.link>
          <.link
            navigate={~p"/artists/#{@artist.id}/revert"}
            id="revert-artist"
            class="btn btn-sm btn-ghost"
          >
            <.icon name="hero-arrow-uturn-left" class="size-4" /> Revert tags…
          </.link>
        </:actions>
      </.header>

      <.discogs_conflict
        :if={@discogs_conflict}
        conflict={@discogs_conflict}
        current={@discogs_link}
        can_edit={@can_edit}
      />
      <.discogs_link :if={@discogs_link} link={@discogs_link} can_edit={@can_edit} />
      <.discogs_candidates
        :if={
          !@discogs_link and @can_edit and @discogs_configured and
            (@discogs_search != nil or @releases != [])
        }
        artist={@artist}
        artist_releases={@releases}
        search={@discogs_search}
      />

      <.cover_grid :if={@releases != []} id="artist-releases">
        <.release_card :for={release <- @releases} release={release} show_artist={false} />
      </.cover_grid>

      <section :if={@appears_on != []} class="space-y-3 pt-4">
        <h2 class="font-semibold">Appears on</h2>
        <.cover_grid id="appears-on">
          <.release_card :for={release <- @appears_on} release={release} />
        </.cover_grid>
      </section>
    </Layouts.app>
    """
  end

  attr :artist, :any, required: true
  attr :artist_releases, :list, required: true
  attr :search, :any, required: true

  defp discogs_candidates(assigns) do
    ~H"""
    <section id="discogs-candidates" class="space-y-3 rounded-box border border-base-300 p-4">
      <h2 class="text-sm font-semibold">Which {@artist.name} is this on Discogs?</h2>

      <p
        :if={is_nil(@search) or is_nil(@search.searched_at)}
        id="discogs-searching"
        class="text-sm text-base-content/60"
      >
        <span class="loading loading-spinner loading-xs" /> Looking on Discogs…
      </p>

      <%= if @search && @search.searched_at do %>
        <p
          :if={@search.candidates == [] or @search.dismissed_at}
          id="discogs-no-candidates"
          class="text-sm text-base-content/60"
        >
          {if @search.dismissed_at,
            do: "None of the suggestions were right.",
            else: "Discogs found nothing for \"#{@search.query}\"."} Search again or paste a link.
        </p>

        <ul :if={!@search.dismissed_at and @search.candidates != []} class="space-y-2">
          <li
            :for={candidate <- @search.candidates}
            id={"discogs-candidate-#{candidate.id}"}
            class="flex items-start gap-3"
          >
            <img
              :if={candidate.image_url}
              src={candidate.image_url}
              alt=""
              class="size-12 shrink-0 rounded object-cover"
              referrerpolicy="no-referrer"
            />
            <div :if={!candidate.image_url} class="size-12 shrink-0 rounded bg-base-200" />
            <div class="min-w-0 flex-1 text-sm">
              <p>
                <a
                  href={Discogs.url(candidate)}
                  target="_blank"
                  rel="noopener"
                  class="link font-medium"
                >
                  {candidate.name}
                </a>
                <span class="text-xs text-base-content/70">
                  · {candidate.overlap} of your {length(@artist_releases)} {ngettext(
                    "Release",
                    "Releases",
                    length(@artist_releases)
                  )}
                </span>
              </p>
              <p :if={candidate.profile} class="line-clamp-2 text-xs text-base-content/60">
                {candidate.profile}
              </p>
            </div>
            <button
              phx-click="discogs-confirm"
              phx-value-id={candidate.id}
              class="btn btn-sm"
            >
              This one
            </button>
          </li>
        </ul>

        <button
          :if={!@search.dismissed_at and @search.candidates != []}
          id="discogs-dismiss"
          phx-click="discogs-dismiss"
          class="btn btn-sm btn-ghost"
        >
          None of these
        </button>
      <% end %>

      <div class="flex flex-wrap gap-3">
        <form id="discogs-search-form" phx-submit="discogs-search" class="join">
          <input
            name="query"
            value={(@search && @search.query) || @artist.name}
            class="input input-sm join-item"
            aria-label="Search Discogs for"
          />
          <button class="btn btn-sm join-item">Search again</button>
        </form>
        <form id="discogs-add-form" phx-submit="discogs-add" class="join">
          <input
            name="url"
            placeholder="https://www.discogs.com/artist/…"
            class="input input-sm join-item"
            aria-label="Discogs artist link"
          />
          <button class="btn btn-sm join-item">Link</button>
        </form>
      </div>
    </section>
    """
  end
end
