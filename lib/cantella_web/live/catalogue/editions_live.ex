defmodule CantellaWeb.Catalogue.EditionsLive do
  @moduledoc """
  Every Release whose edition in one source (Discogs or MusicBrainz)
  waits for an Editor, to choose one after another without leaving the
  page. Each disappears once chosen.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents

  import CantellaWeb.EditionComponents

  alias Cantella.{Discogs, Editions, MusicBrainz}

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(_params, _session, socket) do
    source = to_string(socket.assigns.live_action)

    if connected?(socket) do
      Discogs.subscribe()
      MusicBrainz.subscribe()
    end

    {:ok,
     socket
     |> assign(:source, source)
     |> assign(:page_title, "Find editions on #{Editions.source_name(source)}")
     |> load()}
  end

  defp load(socket) do
    {:ok, waiting} = Editions.waiting(socket.assigns.current_scope, socket.assigns.source)
    assign(socket, :waiting, waiting)
  end

  @impl true
  def handle_event("edition-" <> _ = event, params, socket) do
    {kind, message} = handle_edition_event(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load()}
  end

  @impl true
  def handle_info({source, :changed}, socket) when source in [:discogs, :musicbrainz],
    do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={String.to_existing_atom(@source)} />
      <.header>
        {@page_title}
        <:hint>
          Doubtful matches and editions {Editions.source_name(@source)} couldn't find. Each shows
          which of your Edition details it agrees with — or search and paste when nothing turned up.
          Nothing is linked until you choose.
        </:hint>
      </.header>

      <p :if={@waiting == []} id={"#{@source}-editions-empty"} class="text-sm text-muted">
        No Releases are waiting. <.link navigate={~p"/releases"} class="link">Back to Releases</.link>
      </p>

      <div id={"#{@source}-editions"} class="space-y-4">
        <.edition_picker
          :for={row <- @waiting}
          id={"#{@source}-edition-#{row.release.id}"}
          source={@source}
          release={row.release}
          search={row.search}
          title={false}
        />
      </div>
    </Layouts.app>
    """
  end
end
