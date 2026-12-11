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

    {:ok,
     socket
     |> assign(:page_title, "Identify recordings")
     |> assign(selecting: false, selected: MapSet.new())
     |> init()
     |> load()}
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

  def handle_event("select-mode", _params, socket),
    do: {:noreply, assign(socket, selecting: !socket.assigns.selecting, selected: MapSet.new())}

  def handle_event("tick", %{"id" => id}, socket) do
    selected =
      if id in socket.assigns.selected,
        do: MapSet.delete(socket.assigns.selected, id),
        else: MapSet.put(socket.assigns.selected, id)

    {:noreply, assign(socket, :selected, selected)}
  end

  def handle_event("tick-all", _params, socket) do
    ids = MapSet.new(socket.assigns.waiting, &to_string(&1.fingerprint.id))

    selected =
      if MapSet.subset?(ids, socket.assigns.selected),
        do: MapSet.new(),
        else: ids

    {:noreply, assign(socket, :selected, selected)}
  end

  def handle_event("confirm-selected", _params, socket) do
    scope = socket.assigns.current_scope
    ids = MapSet.to_list(socket.assigns.selected)

    {:noreply,
     socket
     |> assign(selected: MapSet.new())
     |> put_flash(:info, "Taking the best match for #{length(ids)} files…")
     |> start_async(:confirm_selected, fn -> AcoustID.confirm_best(scope, ids) end)}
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
  def handle_async(:confirm_selected, {:ok, {:ok, n}}, socket) do
    {:noreply,
     socket
     |> clear_flash()
     |> put_flash(:info, "#{ngettext("1 file", "%{count} files", n)} identified.")
     |> load()}
  end

  def handle_async(:confirm_selected, {:exit, _reason}, socket),
    do: {:noreply, put_flash(socket, :error, "Couldn't identify those files.")}

  @impl true
  def handle_info({:acoustid, :changed}, socket), do: {:noreply, load(socket)}

  defp bulk_order(row),
    do: {row.release && row.release.title, (row.file && row.file.relative_path) || ""}

  defp best(row), do: List.first(row.fingerprint.alternatives) || %{}
  defp best_title(row), do: best(row)["title"] || "Untitled recording"

  defp best_percent(row) do
    case best(row)["score"] do
      score when is_float(score) -> "#{round(score * 100)}%"
      _ -> "?"
    end
  end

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

      <section :if={@waiting != []} id="bulk-identify" class="mb-4 space-y-2">
        <div class="flex justify-end">
          <button id="select-mode" type="button" phx-click="select-mode" class="btn btn-sm">
            {if @selecting, do: "Done selecting", else: "Select files to identify"}
          </button>
        </div>

        <div :if={@selecting} id="bulk-panel" class="rounded-lg border border-base-300">
          <label class="flex cursor-pointer items-center gap-3 border-b border-base-300 bg-base-200 px-3 py-2 text-sm">
            <input
              type="checkbox"
              id="tick-all"
              phx-click="tick-all"
              checked={MapSet.size(@selected) == length(@waiting)}
              class="checkbox checkbox-sm"
            />
            <span class="font-medium">Select all</span>
            <span id="bulk-stats" class="text-subtle">
              {MapSet.size(@selected)} of {length(@waiting)} files selected
            </span>
          </label>
          <ul class="divide-y divide-base-300">
            <li
              :for={row <- Enum.sort_by(@waiting, &bulk_order/1)}
              id={"bulk-row-#{row.fingerprint.id}"}
            >
              <label class="flex cursor-pointer items-center gap-3 px-3 py-2 text-sm">
                <input
                  type="checkbox"
                  id={"tick-#{row.fingerprint.id}"}
                  phx-click="tick"
                  phx-value-id={row.fingerprint.id}
                  checked={to_string(row.fingerprint.id) in @selected}
                  class="checkbox checkbox-sm"
                />
                <span class="min-w-0 flex-1 truncate">
                  <span class="font-medium">{row_heading(row)}</span>
                  <span :if={row.file} class="text-subtle">
                    · {Path.basename(row.file.relative_path)}
                  </span>
                </span>
                <span class="shrink-0 text-subtle">
                  best match: <span class="text-base-content">{best_title(row)}</span>
                  ({best_percent(row)})
                </span>
              </label>
            </li>
          </ul>
          <div class="flex justify-end border-t border-base-300 bg-base-200 px-3 py-2">
            <button
              id="confirm-selected"
              type="button"
              phx-click="confirm-selected"
              disabled={MapSet.size(@selected) == 0}
              class="btn btn-sm btn-primary"
            >
              Yes, take the best match for {MapSet.size(@selected)} selected
            </button>
          </div>
        </div>
      </section>

      <div :if={!@selecting} class="space-y-2">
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
