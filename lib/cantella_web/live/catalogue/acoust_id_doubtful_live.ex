defmodule CantellaWeb.Catalogue.AcoustIDDoubtfulLive do
  @moduledoc """
  AcoustID identify loop: confirm doubtful recordings, and place
  identified-but-unplaced files on a MusicBrainz release. Nothing is
  written until the Editor chooses.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.AcoustIDComponents

  alias Cantella.{AcoustID, MusicBrainz}

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: AcoustID.subscribe()
    {:ok, socket |> assign(:page_title, "Identify recordings") |> load()}
  end

  defp load(socket) do
    {:ok, waiting} = AcoustID.waiting(socket.assigns.current_scope)
    {:ok, unplaced} = AcoustID.unplaced(socket.assigns.current_scope)

    socket
    |> assign(:waiting, waiting)
    |> assign(:unplaced, unplaced)
    |> assign(:musicbrainz?, MusicBrainz.configured?())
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

  def handle_event("acoustid-place", %{"id" => id, "release" => release}, socket) do
    case AcoustID.place(socket.assigns.current_scope, id, release) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, "Placed on that release.") |> load()}

      {:error, :musicbrainz_off} ->
        {:noreply, put_flash(socket, :error, "Connect MusicBrainz to place files on a release.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Couldn't place that file on the release.")}
    end
  end

  @impl true
  def handle_info({:acoustid, :changed}, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Metadata">
        Identify recordings
        <:hint>
          AcoustID names the recording by sound. When it isn't sure, choose one.
          Files with no album yet need a release chosen before Cantella can
          catalogue them.
        </:hint>
      </.header>

      <.empty :if={@waiting == [] and @unplaced == []} id="acoustid-doubtful-empty">
        No recordings are waiting to be identified.
        <.link navigate={~p"/metadata"} class="link">Back to Metadata</.link>
      </.empty>

      <section :if={@waiting != []} id="acoustid-doubtful" class="space-y-4">
        <h2 class="text-sm font-semibold text-muted">Which recording?</h2>
        <.doubtful_picker
          :for={row <- @waiting}
          id={"acoustid-doubtful-#{row.fingerprint.id}"}
          row={row}
          title={false}
        />
      </section>

      <section :if={@unplaced != []} id="acoustid-unplaced" class="mt-8 space-y-4">
        <h2 class="text-sm font-semibold text-muted">Which release?</h2>
        <.unplaced_picker
          :for={row <- @unplaced}
          id={"acoustid-unplaced-#{row.fingerprint.id}"}
          row={row}
          musicbrainz?={@musicbrainz?}
        />
      </section>
    </Layouts.app>
    """
  end
end
