defmodule CantellaWeb.Catalogue.ReplayGainLive do
  @moduledoc """
  Releases whose ReplayGain is missing or out of date (#97, slice 2),
  written per Release or all at once, each as a Tag Change that can be
  undone like any other.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents
  import CantellaWeb.WorklistComponents

  alias Cantella.{Authorization, ReplayGain}

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: ReplayGain.subscribe()
    {:ok, socket |> assign(:page_title, "ReplayGain") |> init() |> load()}
  end

  @impl true
  def handle_info({:replaygain, :changed}, socket), do: {:noreply, load(socket)}

  defp load(socket), do: assign(socket, :rows, ReplayGain.needing())

  @impl true
  def handle_event("write", params, socket) do
    ids =
      case params do
        %{"id" => id} -> [id]
        _ -> Enum.map(socket.assigns.rows, &elem(&1, 0).id)
      end

    :ok = ReplayGain.write(socket.assigns.current_scope, ids)

    {:noreply,
     put_flash(
       socket,
       :info,
       "Writing ReplayGain to #{ngettext("1 Release", "%{count} Releases", length(ids))}; see Tag History."
     )}
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        can_edit: Authorization.can?(assigns.current_scope, :edit_library),
        artists: by_artist(assigns.rows, fn {release, _statuses} -> release end)
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:replaygain} />
      <.header eyebrow="Manage" icon="hero-tag">
        ReplayGain
        <:actions :if={@can_edit and @rows != []}>
          <button id="replaygain-write-all" phx-click="write" class="btn btn-sm btn-primary">
            Fix all of them
          </button>
        </:actions>
      </.header>

      <.help_panel
        id="replaygain-help"
        steps={[
          "Click an artist to open it.",
          "Each release shows what's wrong: no ReplayGain at all, only some of it, or ReplayGain that's out of date.",
          "Press the button on a release to fix it, or \"Fix all of them\" at the top to fix everything in one go."
        ]}
        note="This writes volume tags into your files. It can be undone from Tag history."
      >
        ReplayGain is a small tag that tells your player how loud each track is, so a quiet album
        and a loud one play at the same volume. Cantella measures your files and writes the tag.
        These releases have none, or it's out of date.
      </.help_panel>

      <p :if={@rows == []} id="replaygain-fine" class="text-sm text-muted">
        All done: every measured release's ReplayGain is up to date.
      </p>

      <div class="space-y-2">
        <.artist_fold
          :for={artist <- @artists}
          id={"replaygain-artist-#{artist.key}"}
          group={artist}
          open={@open}
        >
          <:summary :let={group}>
            {ngettext("1 release to fix", "%{count} releases to fix", length(group.rows))}
          </:summary>
          <.item_fold
            :for={{release, statuses} <- artist.rows}
            id={"replaygain-#{release.id}"}
            key={release.id}
            folded={@folded}
          >
            <:header>
              <span class="font-medium">{release.title}</span>
              <span class="text-xs text-muted">
                {CantellaWeb.CatalogueComponents.edition_line(release)}
              </span>
            </:header>
            <div class="flex flex-wrap items-center gap-2 text-sm">
              <span :for={status <- statuses} class="badge badge-sm badge-warning badge-soft">
                {CantellaWeb.ReplayGainComponents.status_text(status)}
              </span>
              <button
                :if={@can_edit}
                phx-click="write"
                phx-value-id={release.id}
                class="btn btn-sm btn-primary ml-auto"
              >
                {if :missing in statuses, do: "Write ReplayGain", else: "Update ReplayGain"}
              </button>
            </div>
          </.item_fold>
        </.artist_fold>
      </div>
    </Layouts.app>
    """
  end
end
