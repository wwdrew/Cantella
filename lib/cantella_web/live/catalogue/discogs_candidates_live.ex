defmodule CantellaWeb.Catalogue.DiscogsCandidatesLive do
  @moduledoc """
  Every Artist with Candidates waiting, to link to Discogs one after
  another without leaving the page. Each disappears once chosen.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents

  import CantellaWeb.DiscogsComponents

  alias Cantella.Discogs

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Discogs.subscribe()
    {:ok, socket |> assign(:page_title, "Link to Discogs") |> load()}
  end

  defp load(socket) do
    {:ok, waiting} = Discogs.waiting(socket.assigns.current_scope)
    assign(socket, :waiting, waiting)
  end

  @impl true
  def handle_event("discogs-" <> _ = event, params, socket) do
    {kind, message} = handle_discogs_event(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load()}
  end

  @impl true
  def handle_info({:discogs, :changed}, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:artists} />
      <.header>
        Link to Discogs
        <:hint>
          Choose which Discogs artist each of these is. Nothing is linked until you choose.
        </:hint>
      </.header>

      <.empty :if={@waiting == []} id="discogs-candidates-empty">
        No Artists are waiting to be linked.
        <.link navigate={~p"/artists"} class="link">Back to Artists</.link>
      </.empty>

      <div id="discogs-waiting" class="space-y-4">
        <.candidate_picker
          :for={row <- @waiting}
          id={"discogs-artist-#{row.artist.id}"}
          artist={row.artist}
          release_count={row.releases}
          search={row.search}
          title={false}
          collapse_tools
        />
      </div>
    </Layouts.app>
    """
  end
end
