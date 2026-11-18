defmodule CantellaWeb.Catalogue.ArtistLive do
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents
  import CantellaWeb.DiscogsComponents

  alias Cantella.{Authorization, Catalogue, Discogs}

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Catalogue.get_artist(socket.assigns.current_scope, id) do
      {:ok, result} ->
        if connected?(socket) do
          Cantella.Tagging.subscribe_artist(result.artist.id)
          Cantella.Catalogue.Grouping.subscribe()
          Discogs.subscribe()
          Cantella.MusicBrainz.subscribe()
        end

        {:ok,
         socket
         |> assign(:page_title, result.artist.name)
         |> assign(:can_edit, Authorization.can?(socket.assigns.current_scope, :edit_library))
         |> assign(
           :can_search,
           Authorization.can?(socket.assigns.current_scope, :edit_library) and
             Cantella.Acquisition.configured?()
         )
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
      discogs_search: Discogs.search_for(id),
      checklist:
        Cantella.Discogs.Checklist.checklist(
          socket.assigns.current_scope,
          id,
          socket.assigns.releases
        )
    )
  end

  @impl true
  def handle_event("discogs-" <> _ = event, params, socket) do
    {kind, message} = handle_discogs_event(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load_discogs()}
  end

  @impl true
  def handle_info({:discogs, :changed}, socket), do: {:noreply, load_discogs(socket)}
  def handle_info({:musicbrainz, :changed}, socket), do: {:noreply, load_discogs(socket)}

  def handle_info({:release_groups, :changed}, socket) do
    case Catalogue.get_artist(socket.assigns.current_scope, socket.assigns.artist.id) do
      {:ok, result} -> {:noreply, socket |> assign(result) |> load_discogs()}
      {:error, _} -> {:noreply, socket}
    end
  end

  # An Artist edit renames this Artist in place, or merges it into one
  # that already had the new name.
  def handle_info({:tag_change, change}, socket) do
    case Catalogue.get_artist(socket.assigns.current_scope, socket.assigns.artist.id) do
      {:ok, result} ->
        {:noreply,
         socket |> assign(:page_title, result.artist.name) |> assign(result) |> load_discogs()}

      {:error, _} ->
        name = change.details["name"]

        merged =
          name && Cantella.Repo.get_by(Cantella.Catalogue.Artist, name_key: Catalogue.key(name))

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
          <.link
            :if={@releases != []}
            navigate={~p"/releases/convert?#{[ids: Enum.map_join(@releases, ",", & &1.id)]}"}
            id="convert-artist"
            class="btn btn-sm btn-ghost"
          >
            <.icon name="hero-arrow-path-rounded-square" class="size-4" /> Convert…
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
      <.candidate_picker
        :if={
          !@discogs_link and @can_edit and @discogs_configured and
            (@discogs_search != nil or @releases != [])
        }
        id="discogs-candidates"
        artist={@artist}
        release_count={length(@releases)}
        search={@discogs_search}
      />

      <.discography
        :if={@checklist}
        checklist={@checklist}
        artist={@artist}
        can_edit={@can_edit}
        can_search={@can_search}
      />

      <.cover_grid :if={!@checklist and @releases != []} id="artist-releases">
        <.release_group_card
          :for={entry <- Catalogue.by_release_group(@releases)}
          entry={entry}
          show_artist={false}
        />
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
end
