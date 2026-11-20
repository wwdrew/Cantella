defmodule CantellaWeb.Catalogue.AcoustIDDoubtfulLive do
  @moduledoc """
  Every fingerprint AcoustID wasn't sure about, so an Editor can choose
  which MusicBrainz recording it is — or None of these — without leaving
  the page. Each disappears once chosen.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.AcoustIDComponents

  alias Cantella.AcoustID

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: AcoustID.subscribe()
    {:ok, socket |> assign(:page_title, "Identify recordings") |> load()}
  end

  defp load(socket) do
    {:ok, waiting} = AcoustID.waiting(socket.assigns.current_scope)
    assign(socket, :waiting, waiting)
  end

  @impl true
  def handle_event("acoustid-confirm", %{"id" => id, "recording" => recording}, socket) do
    case AcoustID.confirm(socket.assigns.current_scope, id, recording) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, "Recording identified.") |> load()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Couldn't identify that recording.")}
    end
  end

  def handle_event("acoustid-dismiss", %{"id" => id}, socket) do
    case AcoustID.dismiss(socket.assigns.current_scope, id) do
      :ok ->
        {:noreply, socket |> put_flash(:info, "None of those recordings were right.") |> load()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Couldn't dismiss those alternatives.")}
    end
  end

  @impl true
  def handle_info({:acoustid, :changed}, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        Identify recordings
        <:subtitle>
          AcoustID wasn't sure which MusicBrainz recording these are. Nothing is
          identified until you choose.
        </:subtitle>
      </.header>

      <.empty :if={@waiting == []} id="acoustid-doubtful-empty">
        No recordings are waiting to be identified.
        <.link navigate={~p"/metadata"} class="link">Back to Metadata</.link>
      </.empty>

      <div id="acoustid-doubtful" class="space-y-4">
        <.doubtful_picker
          :for={row <- @waiting}
          id={"acoustid-doubtful-#{row.fingerprint.id}"}
          row={row}
          title={false}
        />
      </div>
    </Layouts.app>
    """
  end
end
