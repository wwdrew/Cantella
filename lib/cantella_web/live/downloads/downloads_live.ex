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
    assign(socket, :queue, history)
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

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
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

      <div role="tablist" class="tabs tabs-border mb-4">
        <.link
          :for={{tab, label} <- [queue: "Queue", history: "History", blocklist: "Blocklist"]}
          id={"tab-#{tab}"}
          role="tab"
          patch={if tab == :queue, do: ~p"/downloads", else: ~p"/downloads?tab=#{tab}"}
          class={["tab", @tab == tab && "tab-active"]}
        >
          {label}
        </.link>
      </div>

      <p :if={!@configured} id="downloads-not-configured" class="mb-4 text-sm text-base-content/70">
        Nothing is set up to download with yet:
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

      <p :if={@queue == [] and @tab == :queue} id="queue-empty" class="text-sm text-base-content/60">
        Nothing in the queue. Search for an album from its artist's Discography.
      </p>
      <p
        :if={@queue == [] and @tab == :history}
        id="history-empty"
        class="text-sm text-base-content/60"
      >
        Nothing finished with yet.
      </p>

      <div :if={@tab == :blocklist}>
        <p :if={@blocklist == []} id="blocklist-empty" class="text-sm text-base-content/60">
          Nothing's on the Blocklist. A download that fails, or an import you ignore, goes here
          so it's never grabbed again.
        </p>
        <ul
          :if={@blocklist != []}
          id="blocklist"
          class="divide-y divide-base-300 rounded-box border border-base-300"
        >
          <li
            :for={entry <- @blocklist}
            id={"blocked-#{entry.id}"}
            class="flex flex-wrap items-center gap-3 px-4 py-3"
          >
            <div class="min-w-0 flex-1">
              <p class="font-medium break-words">{entry.title}</p>
              <p class="text-xs text-base-content/70">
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
        class="divide-y divide-base-300 rounded-box border border-base-300"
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
            <span :if={download.artist} class="text-sm text-base-content/70">
              for
              <.link navigate={~p"/artists/#{download.artist.id}"} class="hover:underline">
                {download.artist.name}
              </.link>
              – {download.target_title}{if download.edition_title, do: " (#{download.edition_title})"}
            </span>
          </div>
          <div class="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-base-content/70">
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
            class="font-mono text-xs text-base-content/60"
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
