defmodule CantellaWeb.Catalogue.AcoustIDDoubtfulLive do
  @moduledoc """
  AcoustID identify loop: confirm doubtful recordings, and place
  identified-but-unplaced files on a MusicBrainz release. Nothing is
  written until the Editor chooses.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents

  import CantellaWeb.AcoustIDComponents
  import CantellaWeb.WorklistComponents

  alias Cantella.{AcoustID, MusicBrainz}

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: AcoustID.subscribe()
    {:ok, socket |> assign(:page_title, "Identify recordings") |> init() |> load()}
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

  @no_album %{artist_id: nil, artist: %{name: "Files with no album yet"}}

  defp artists(waiting, unplaced) do
    (Enum.map(waiting, &Map.put(&1, :kind, :doubtful)) ++
       Enum.map(unplaced, &Map.put(&1, :kind, :unplaced)))
    |> by_artist(&(&1.release || @no_album))
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :artists, artists(assigns.waiting, assigns.unplaced))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:recordings} />
      <.header eyebrow="Manage" icon="hero-tag">{@page_title}</.header>

      <.help_panel
        id="acoustid-help"
        steps={[
          "Click an artist to open it. Files that don't belong to an album yet are under \"Files with no album yet\".",
          "Each file shows what AcoustID thinks it is, with a percentage for how sure it is. Higher is better.",
          "Press \"Yes, this is it\" on the right one. If none is right, press \"None of these are right\".",
          "For a file with no album, pick which release it belongs on."
        ]}
      >
        AcoustID listens to the audio and says which song it is. For these files it wasn't sure, or
        it found the song but the file has no album. Your answer is how Cantella learns what each
        file really is.
      </.help_panel>

      <.empty :if={@waiting == [] and @unplaced == []} id="acoustid-doubtful-empty">
        No recordings are waiting to be identified.
      </.empty>

      <div class="space-y-2">
        <.artist_fold
          :for={artist <- @artists}
          id={"acoustid-artist-#{artist.key}"}
          group={artist}
          open={@open}
        >
          <:summary :let={group}>
            {ngettext("1 file to check", "%{count} files to check", length(group.rows))}
          </:summary>
          <.item_fold
            :for={row <- artist.rows}
            id={"acoustid-item-#{row.fingerprint.id}"}
            key={to_string(row.fingerprint.id)}
            folded={@folded}
          >
            <:header>
              <span class="font-medium">{row_heading(row)}</span>
              <span class="ml-auto text-xs text-muted">
                <%= if row.kind == :doubtful do %>
                  {ngettext(
                    "1 possible recording",
                    "%{count} possible recordings",
                    length(row.fingerprint.alternatives)
                  )}
                <% else %>
                  {ngettext(
                    "1 possible release",
                    "%{count} possible releases",
                    length(row.fingerprint.releases)
                  )}
                <% end %>
              </span>
            </:header>
            <.doubtful_picker
              :if={row.kind == :doubtful}
              id={"acoustid-doubtful-#{row.fingerprint.id}"}
              row={row}
              title={false}
              heading={false}
            />
            <.unplaced_picker
              :if={row.kind == :unplaced}
              id={"acoustid-unplaced-#{row.fingerprint.id}"}
              row={row}
              musicbrainz?={@musicbrainz?}
              heading={false}
            />
          </.item_fold>
        </.artist_fold>
      </div>
    </Layouts.app>
    """
  end
end
