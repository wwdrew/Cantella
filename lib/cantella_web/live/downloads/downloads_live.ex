defmodule CantellaWeb.Downloads.DownloadsLive do
  @moduledoc """
  Downloads (#119, #120). The Queue: what's being downloaded for
  Cantella, with its progress and time left as the Download Client
  reports them (asked again every few seconds while the page is open),
  and finished Downloads being imported or waiting for an Editor.
  History: what was imported, ignored, failed or removed. The Blocklist
  (#123): results never grabbed again, each with why, until taken off.
  """
  use CantellaWeb, :live_view

  alias Cantella.Acquisition
  alias Cantella.Acquisition.DownloadClient
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @every 5_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Acquisition.subscribe()
      Process.send_after(self(), :refresh, 0)
    end

    {:ok,
     assign(socket,
       page_title: "Downloads",
       configured: Acquisition.configured?(),
       tab: :queue,
       blocked: MapSet.new(),
       blocklist: []
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab =
      case params["tab"] do
        "history" -> :history
        "blocklist" -> :blocklist
        _ -> :queue
      end

    {:noreply, socket |> assign(:tab, tab) |> load()}
  end

  defp load(%{assigns: %{tab: :blocklist}} = socket) do
    {:ok, entries} = Cantella.Acquisition.Blocklist.list(socket.assigns.current_scope)
    assign(socket, queue: [], blocklist: entries)
  end

  defp load(%{assigns: %{tab: :history}} = socket) do
    {:ok, history} = Acquisition.history(socket.assigns.current_scope)

    assign(socket,
      queue: history,
      blocked: Cantella.Acquisition.Blocklist.blocked_downloads(history)
    )
  end

  defp load(socket) do
    {:ok, queue} = Acquisition.queue(socket.assigns.current_scope)
    assign(socket, :queue, queue)
  end

  @impl true
  def handle_info({:acquisition, :changed}, socket), do: {:noreply, load(socket)}

  def handle_info(:refresh, socket) do
    socket =
      if Acquisition.watching?(),
        do: start_async(socket, :refresh, fn -> Acquisition.refresh() end),
        else: socket

    Process.send_after(self(), :refresh, @every)
    {:noreply, socket}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:refresh, _result, socket), do: {:noreply, socket}

  @impl true
  def handle_event("unblock", %{"id" => id}, socket) do
    :ok = Cantella.Acquisition.Blocklist.remove(socket.assigns.current_scope, id)
    {:noreply, socket |> put_flash(:info, "Taken off the Blocklist.") |> load()}
  end

  def handle_event("block", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    download = socket.assigns.queue |> Enum.find(&(&1.id == id))

    result =
      download &&
        Cantella.Acquisition.Blocklist.block(
          scope,
          download,
          "Blocked by hand after it was grabbed"
        )

    socket =
      case result do
        {:ok, _entry} ->
          put_flash(
            socket,
            :info,
            "It won't be grabbed again. You can take it off the Blocklist."
          )

        {:error, :no_key} ->
          put_flash(
            socket,
            :error,
            "That download has nothing to tell it apart by, so it can't be blocked."
          )

        _ ->
          put_flash(socket, :error, "That download has gone; reload the page.")
      end

    {:noreply, load(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Discover" icon="hero-arrow-down-tray">
        Downloads
        <:subtitle>What Cantella is downloading, as each Download Client reports it.</:subtitle>
      </.header>

      <.form
        :if={Cantella.Authorization.can?(@current_scope, :edit_library)}
        for={%{}}
        id="free-search"
        action={~p"/downloads/search"}
        method="get"
        class="mb-4 flex items-center gap-2"
      >
        <input
          type="search"
          name="q"
          placeholder="Search the indexers and Soulseek for anything"
          class="input input-sm w-96"
        />
        <button class="btn btn-sm">Search</button>
      </.form>

      <.tabs>
        <:tab
          :for={{tab, label} <- [queue: "Queue", history: "History", blocklist: "Blocklist"]}
          id={"tab-#{tab}"}
          patch={if tab == :queue, do: ~p"/downloads", else: ~p"/downloads?tab=#{tab}"}
          active={@tab == tab}
        >
          {label}
        </:tab>
      </.tabs>

      <p :if={!@configured} id="downloads-not-configured" class="mb-4 text-sm text-subtle">
        Downloads aren't set up:
        <.link
          :if={Cantella.Authorization.can?(@current_scope, :manage_settings)}
          navigate={~p"/settings/acquisition"}
          class="link"
        >
          connect Prowlarr (or add an indexer) and a Download Client
        </.link>
        <span :if={!Cantella.Authorization.can?(@current_scope, :manage_settings)}>
          an Admin can connect Prowlarr (or add an indexer) and a Download Client
        </span>.
      </p>

      <.empty :if={@queue == [] and @tab == :queue} id="queue-empty">
        Nothing in the queue.
      </.empty>
      <.empty :if={@queue == [] and @tab == :history} id="history-empty">
        Nothing finished with yet.
      </.empty>

      <div :if={@tab == :blocklist}>
        <.empty :if={@blocklist == []} id="blocklist-empty">
          Nothing's on the Blocklist.
        </.empty>
        <ul
          :if={@blocklist != []}
          id="blocklist"
          class="row-list"
        >
          <li
            :for={entry <- @blocklist}
            id={"blocked-#{entry.id}"}
            class="flex flex-wrap items-center gap-3 px-4 py-3"
          >
            <div class="min-w-0 flex-1">
              <p class="font-medium break-words">{entry.title}</p>
              <p class="text-xs text-subtle">
                {entry.reason} · {entry.indexer} · {Format.datetime(entry.inserted_at)}
              </p>
            </div>
            <button
              :if={Cantella.Authorization.can?(@current_scope, :edit_library)}
              phx-click="unblock"
              phx-value-id={entry.id}
              class="btn btn-xs btn-ghost"
            >
              Take off
            </button>
          </li>
        </ul>
      </div>

      <ul
        :if={@queue != []}
        id="queue"
        class="row-list"
      >
        <li
          :for={download <- @queue}
          id={"download-#{download.id}"}
          data-status={download.status}
          class="space-y-1 px-4 py-3"
        >
          <div class="flex flex-wrap items-baseline gap-x-2">
            <.link
              navigate={~p"/downloads/#{download.id}"}
              class="font-medium break-words hover:underline"
            >
              {download.title}
            </.link>
            <span :if={download.artist} class="text-sm text-subtle">
              for
              <.link navigate={~p"/artists/#{download.artist.id}"} class="hover:underline">
                {download.artist.name}
              </.link>
              – {download.target_title}{if download.edition_title, do: " (#{download.edition_title})"}
            </span>
          </div>
          <div class="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-subtle">
            <span class={["download-status font-medium", status_class(download.status)]}>
              {status_text(download)}
            </span>
            <progress
              :if={download.status in [:queued, :downloading, :paused]}
              class="progress progress-primary w-40"
              value={round(download.progress * 100)}
              max="100"
            />
            <span :if={download.status in [:downloading, :paused]} class="tabular-nums">
              {round(download.progress * 100)}%
            </span>
            <span :if={download.size} class="tabular-nums">{Format.size(download.size)}</span>
            <span :if={download.eta_seconds && download.status == :downloading} class="tabular-nums">
              {eta(download.eta_seconds)} left
            </span>
            <span :if={download.download_client}>
              {DownloadClient.kind_name(download.download_client.kind)}
            </span>
            <span>{download.indexer}</span>
            <span>
              grabbed {Format.datetime(download.inserted_at)}{if download.grabbed_by,
                do: " by #{download.grabbed_by.username}"}
            </span>
          </div>
          <p :if={download.error} class="text-xs text-error">{download.error}</p>
          <p
            :if={@tab == :history and MapSet.member?(@blocked, download.id)}
            id={"blocked-mark-#{download.id}"}
            class="text-xs text-subtle"
          >
            On the Blocklist: it won't be grabbed again.
          </p>
          <button
            :if={
              @tab == :history and download.status in [:imported, :removed] and
                not MapSet.member?(@blocked, download.id) and
                Cantella.Authorization.can?(@current_scope, :edit_library)
            }
            id={"block-#{download.id}"}
            phx-click="block"
            phx-value-id={download.id}
            class="btn btn-xs btn-ghost"
            title="Never grab this result again. Its files stay where they are."
          >
            Don't grab this again
          </button>
          <p :if={download.status == :waiting} class="text-xs">
            <.link navigate={~p"/downloads/#{download.id}"} class="link text-warning">
              {List.first(download.problems)} Choose what to do →
            </.link>
          </p>
          <p :if={download.status == :imported and download.release} class="text-xs">
            Imported into
            <.link navigate={~p"/releases/#{download.release.id}"} class="link">
              {download.release.title}
            </.link>
            <span :if={download.storage_root}>in {download.storage_root.name}</span>
          </p>
          <p
            :if={download.status == :completed && download.local_path}
            class="font-mono text-xs text-muted"
          >
            {download.local_path}
          </p>
        </li>
      </ul>
    </Layouts.app>
    """
  end

  @doc "A Download's status in words."
  def status_text(%{status: :queued}), do: "Queued"
  def status_text(%{status: :downloading, client_status: "stalledDL"}), do: "Stalled"
  def status_text(%{status: :downloading, progress: p}) when p >= 0.99, do: "Finishing"
  def status_text(%{status: :downloading}), do: "Downloading"
  def status_text(%{status: :paused}), do: "Paused"
  def status_text(%{status: :completed}), do: "Finished, about to be imported"
  def status_text(%{status: :checking}), do: "Checking its files"
  def status_text(%{status: :waiting}), do: "Waiting for you"
  def status_text(%{status: :importing}), do: "Importing"
  def status_text(%{status: :imported}), do: "Imported"
  def status_text(%{status: :ignored}), do: "Ignored"
  def status_text(%{status: :failed}), do: "Failed"
  def status_text(%{status: :removed}), do: "Removed"

  defp status_class(:failed), do: "text-error"
  defp status_class(:waiting), do: "text-warning"
  defp status_class(:imported), do: "text-success"
  defp status_class(_), do: nil

  defp eta(seconds) when seconds < 60, do: "#{seconds} s"
  defp eta(seconds) when seconds < 3600, do: "#{div(seconds, 60)} min"
  defp eta(seconds), do: "#{div(seconds, 3600)} h #{rem(div(seconds, 60), 60)} min"
end
