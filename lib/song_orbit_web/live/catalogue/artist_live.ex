defmodule SongOrbitWeb.Catalogue.ArtistLive do
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.CatalogueComponents

  alias SongOrbit.Catalogue

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Catalogue.get_artist(socket.assigns.current_scope, id) do
      {:ok, result} ->
        if connected?(socket), do: SongOrbit.Tagging.subscribe_artist(result.artist.id)
        {:ok, socket |> assign(:page_title, result.artist.name) |> assign(result)}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That Artist isn't in the catalogue.")
         |> push_navigate(to: ~p"/artists")}
    end
  end

  # An Artist edit renames this Artist in place, or merges it into one
  # that already had the new name.
  @impl true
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
        <:actions :if={SongOrbit.Authorization.can?(@current_scope, :edit_library)}>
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
end
