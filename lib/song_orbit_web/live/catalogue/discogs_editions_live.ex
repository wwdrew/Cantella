defmodule SongOrbitWeb.Catalogue.DiscogsEditionsLive do
  @moduledoc """
  Every Release whose Discogs edition waits for an Editor, to choose one
  after another without leaving the page. Each disappears once chosen.
  """
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.DiscogsComponents

  alias SongOrbit.Discogs
  alias SongOrbit.Discogs.Editions

  on_mount {SongOrbitWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Discogs.subscribe()
    {:ok, socket |> assign(:page_title, "Find editions on Discogs") |> load()}
  end

  defp load(socket) do
    {:ok, waiting} = Editions.waiting(socket.assigns.current_scope)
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
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Find editions on Discogs
        <:subtitle>
          SongOrbit wasn't sure which Discogs release these are. Each shows which of your Edition
          details it agrees with. Nothing is linked until you choose.
        </:subtitle>
      </.header>

      <p :if={@waiting == []} id="discogs-editions-empty" class="text-sm text-base-content/60">
        No Releases are waiting. <.link navigate={~p"/releases"} class="link">Back to Releases</.link>
      </p>

      <div id="discogs-editions" class="space-y-4">
        <.edition_picker
          :for={row <- @waiting}
          id={"discogs-edition-#{row.release.id}"}
          release={row.release}
          search={row.search}
          title={false}
        />
      </div>
    </Layouts.app>
    """
  end
end
