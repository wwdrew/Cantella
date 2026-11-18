defmodule CantellaWeb.Downloads.DownloadLive do
  @moduledoc """
  One Download (#120): what's in it beside the edition it was matched
  to, and, while it waits for an Editor, Lidarr's Manual Import choices:
  import it with that edition anyway, match it to another MusicBrainz
  release, import it as it is, or ignore it.
  """
  use CantellaWeb, :live_view

  alias Cantella.{Acquisition, Authorization}
  alias Cantella.Acquisition.{DownloadClient, Import}
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket), do: Acquisition.subscribe()

    {:ok,
     socket
     |> assign(
       id: id,
       can_edit: Authorization.can?(socket.assigns.current_scope, :edit_library),
       working: false
     )
     |> load()}
  end

  defp load(socket) do
    download = Acquisition.get_download!(socket.assigns.id)

    # An upgrade not yet dealt with (#124): the lossy files it left.
    left =
      if download.upgrade_from && !download.notice_dismissed_at,
        do: Cantella.Acquisition.Upgrades.lossy_left(download),
        else: []

    assign(socket,
      download: download,
      page_title: download.title,
      lossy_left: left,
      recycle_bin: Cantella.Library.RecycleBin.path()
    )
  end

  @impl true
  def handle_info({:acquisition, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("accept", _params, socket),
    do: work(socket, &Import.accept(&1, &2), "Importing it with this edition.")

  def handle_event("as-is", params, socket) do
    kind = if params["uncatalogued"] in [nil, ""], do: nil, else: params["uncatalogued"]
    work(socket, &Import.as_is(&1, &2, kind), "Importing it as it is.")
  end

  def handle_event("keep-both", _params, socket),
    do: work(socket, &Cantella.Acquisition.Upgrades.keep_both(&1, &2), "Kept both.")

  def handle_event("remove-lossy", _params, socket),
    do:
      work(
        socket,
        &Cantella.Acquisition.Upgrades.remove_lossy(&1, &2),
        "The lossy files are in the Recycle Bin."
      )

  def handle_event("ignore", _params, socket),
    do: work(socket, &Import.ignore(&1, &2), "Ignored: nothing is imported.")

  def handle_event("recheck", params, socket) do
    release = if String.trim(params["release"] || "") == "", do: nil, else: params["release"]
    work(socket, &Import.recheck(&1, &2, release), "Checking it again.")
  end

  defp work(socket, fun, message) do
    scope = socket.assigns.current_scope
    download = socket.assigns.download

    {:noreply,
     socket
     |> assign(:working, true)
     |> start_async(:work, fn -> {fun.(scope, download), message} end)}
  end

  @impl true
  def handle_async(:work, {:ok, {{:ok, _download}, message}}, socket),
    do: {:noreply, socket |> assign(:working, false) |> put_flash(:info, message) |> load()}

  def handle_async(:work, {:ok, {{:error, message}, _}}, socket) when is_binary(message),
    do: {:noreply, socket |> assign(:working, false) |> put_flash(:error, message) |> load()}

  def handle_async(:work, _result, socket),
    do:
      {:noreply,
       socket |> assign(:working, false) |> put_flash(:error, "That didn't work.") |> load()}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        <span class="break-words">{@download.title}</span>
        <:subtitle>
          <span :if={@download.artist}>
            Grabbed for
            <.link navigate={~p"/artists/#{@download.artist.id}"} class="hover:underline">
              {@download.artist.name}
            </.link>
            – {@download.target_title}{if @download.edition_title, do: " (#{@download.edition_title})"} ·
          </span>
          {@download.indexer}
          <span :if={@download.download_client}>
            · {DownloadClient.kind_name(@download.download_client.kind)}
          </span>
        </:subtitle>
        <:actions>
          <.link navigate={~p"/downloads"} class="btn btn-sm btn-ghost">Queue</.link>
        </:actions>
      </.header>

      <p id="download-status" data-status={@download.status} class="text-sm">
        <span class="font-medium">{CantellaWeb.Downloads.DownloadsLive.status_text(@download)}</span>
        <span :if={@download.imported_at}>· {Format.datetime(@download.imported_at)}</span>
        <span :if={@download.decided_by}>· decided by {@download.decided_by.username}</span>
        <.link
          :if={@download.status == :imported and @download.release}
          navigate={~p"/releases/#{@download.release.id}"}
          class="link"
        >
          · {@download.release.title}
        </.link>
        <.link
          :if={@download.tag_change_id}
          navigate={~p"/tags/changes/#{@download.tag_change_id}"}
          class="link"
        >
          · its Tag Change
        </.link>
      </p>
      <p :if={@download.local_path} class="font-mono text-xs text-base-content/60">
        {@download.local_path}
      </p>
      <p
        :if={@download.status == :checking}
        id="download-checking"
        class="mt-2 flex flex-wrap items-center gap-2 text-xs text-base-content/70"
      >
        Checking reads every file, fingerprints it and looks it up, in the background.
        <button
          :if={@can_edit}
          id="check-again-stuck"
          phx-click="recheck"
          disabled={@working}
          class="btn btn-xs"
        >
          Check again
        </button>
        <span :if={@can_edit}>if it's been stuck here.</span>
      </p>

      <section
        :if={@download.problems != []}
        id="download-problems"
        class="mt-4 space-y-1 rounded-box border border-warning/50 bg-warning/5 p-3 text-sm"
      >
        <p :for={problem <- @download.problems} class="flex items-start gap-1">
          <.icon name="hero-exclamation-triangle" class="mt-0.5 size-4 shrink-0 text-warning" />
          {problem}
        </p>
      </section>

      <section
        :if={@download.upgrade_from && !@download.notice_dismissed_at}
        id="upgraded"
        class="mt-4 space-y-2 rounded-box border border-success/40 bg-success/5 p-4 text-sm"
      >
        <h2 class="font-semibold">
          Upgraded: {(@download.release && @download.release.title) || @download.target_title}
        </h2>
        <p>
          Now held as {Cantella.Acquisition.Rules.quality_name(
            Cantella.Acquisition.Upgrades.held(@download.release_id) || "unknown"
          )}, alongside the {Cantella.Acquisition.Rules.quality_name(@download.upgrade_from)} it was
          held as. The older files are kept as Copies: Cantella never removes them by itself.
        </p>
        <ul :if={@lossy_left != []} class="font-mono text-xs text-base-content/70">
          <li :for={file <- @lossy_left}>{file.storage_root.name}: {file.relative_path}</li>
        </ul>
        <div :if={@can_edit} class="flex flex-wrap items-center gap-2">
          <button
            :if={@lossy_left != []}
            id="remove-lossy"
            phx-click="remove-lossy"
            disabled={@working or is_nil(@recycle_bin)}
            data-confirm={"Move these #{length(@lossy_left)} lossy files to the Recycle Bin? They aren't deleted: you can get them back from there."}
            class="btn btn-sm"
          >
            Remove lossy files
          </button>
          <button
            id="keep-both"
            phx-click="keep-both"
            disabled={@working}
            class="btn btn-sm btn-ghost"
          >
            Keep both
          </button>
          <span :if={is_nil(@recycle_bin) and @lossy_left != []} class="text-xs text-base-content/60">
            Set a Recycle Bin in <.link navigate={~p"/recycle-bin"} class="link">Recycle Bin</.link>
            to remove them.
          </span>
        </div>
      </section>

      <section
        :if={@can_edit and @download.status == :waiting}
        id="manual-import"
        class="mt-4 space-y-3 rounded-box border border-base-300 p-4"
      >
        <h2 class="font-semibold">Manual Import</h2>
        <div class="flex flex-wrap gap-2">
          <button
            :if={@download.match}
            id="import-accept"
            phx-click="accept"
            disabled={@working}
            class="btn btn-sm btn-primary"
          >
            Import as {@download.match["title"]} ({@download.match["summary"]})
          </button>
          <form
            :if={@download.files != []}
            id="import-as-is-form"
            phx-submit="as-is"
            class="join"
          >
            <button
              id="import-as-is"
              disabled={@working}
              data-confirm="Import the files named from their own tags, without tagging them?"
              class="btn btn-sm join-item"
            >
              Import as it is
            </button>
            <select
              name="uncatalogued"
              id="import-uncatalogued"
              class="select select-sm join-item w-auto"
            >
              <option value="">as an ordinary Release</option>
              {Phoenix.HTML.Form.options_for_select(
                Enum.map(Cantella.Catalogue.Uncatalogued.kinds(), fn {kind, label} ->
                  {"as an Uncatalogued Release: #{String.downcase(label)}", kind}
                end),
                nil
              )}
            </select>
          </form>
          <button
            id="import-ignore"
            phx-click="ignore"
            disabled={@working}
            data-confirm="Ignore it? Nothing is imported, and it stays in the Download Client."
            class="btn btn-sm btn-ghost text-error"
          >
            Ignore
          </button>
        </div>
        <.form
          for={%{}}
          id="import-recheck"
          phx-submit="recheck"
          class="flex flex-wrap items-center gap-2 text-sm"
        >
          <input
            type="text"
            name="release"
            placeholder="A MusicBrainz release's address, or leave blank"
            class="input input-sm w-96"
          />
          <button class="btn btn-sm" disabled={@working}>
            <span :if={@working} class="loading loading-spinner loading-xs" /> Check again
          </button>
          <span class="text-xs text-base-content/60">
            against that release, or as before
          </span>
        </.form>
      </section>

      <section :if={@download.files != []} id="download-files" class="mt-6 overflow-x-auto">
        <h2 class="mb-2 font-semibold">
          Files
          <span :if={@download.match} class="font-normal text-base-content/70">
            beside
            <a
              href={"https://musicbrainz.org/release/#{@download.match["release_id"]}"}
              target="_blank"
              rel="noopener noreferrer"
              class="link"
            >
              {@download.match["title"]} by {@download.match["artist"]}
            </a>
            ({@download.match["summary"]})
          </span>
        </h2>
        <table class="table table-sm">
          <thead>
            <tr>
              <th>File</th>
              <th class="text-right">Length</th>
              <th>Identified as</th>
              <th :if={@download.match}>Edition's track</th>
              <th :if={@download.match} class="text-right">Length</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={{file, i} <- Enum.with_index(@download.files)} id={"file-#{i}"}>
              <td class="font-mono text-xs break-all">
                {file["dest"] || Path.basename(file["path"])}
              </td>
              <td class="text-right tabular-nums">{Format.duration(file["duration_ms"])}</td>
              <td>
                <span :if={file["recording_id"]} class="text-success">
                  <.icon name="hero-check" class="size-4" /> by its sound
                </span>
                <span :if={!file["recording_id"]} class="text-base-content/50">Not by its sound</span>
              </td>
              <%= if @download.match do %>
                <% track = Enum.find(@download.match["tracks"], &(&1["file"] == i)) %>
                <td :if={track}>{track["number"]}. {track["title"]}</td>
                <td :if={track} class="text-right tabular-nums">
                  {Format.duration(track["length_ms"])}
                </td>
                <td :if={!track} colspan="2" class="text-warning">Not on this edition</td>
              <% end %>
            </tr>
            <%= if @download.match do %>
              <tr
                :for={track <- Enum.filter(@download.match["tracks"], &is_nil(&1["file"]))}
                class="text-warning"
              >
                <td colspan="3">Missing</td>
                <td>{track["number"]}. {track["title"]}</td>
                <td class="text-right tabular-nums">{Format.duration(track["length_ms"])}</td>
              </tr>
            <% end %>
          </tbody>
        </table>
      </section>
    </Layouts.app>
    """
  end
end
