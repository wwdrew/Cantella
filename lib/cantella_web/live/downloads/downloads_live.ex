defmodule CantellaWeb.Downloads.DownloadsLive do
  @moduledoc """
  Downloads → Queue (#119): what's being downloaded for Cantella, with
  its progress and time left as the Download Client reports them, asked
  again every few seconds while the page is open. History and the
  Blocklist come with #120 and #123.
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
     socket
     |> assign(page_title: "Downloads", configured: Acquisition.configured?())
     |> load()}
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
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Downloads
        <:subtitle>What Cantella is downloading, as each Download Client reports it.</:subtitle>
      </.header>

      <div role="tablist" class="tabs tabs-border mb-4">
        <span role="tab" class="tab tab-active">Queue</span>
      </div>

      <p :if={!@configured} id="downloads-not-configured" class="mb-4 text-sm text-base-content/70">
        Nothing is set up to download with yet:
        <.link
          :if={Cantella.Authorization.can?(@current_scope, :manage_settings)}
          navigate={~p"/settings/acquisition"}
          class="link"
        >
          connect Prowlarr and a Download Client
        </.link>
        <span :if={!Cantella.Authorization.can?(@current_scope, :manage_settings)}>
          an Admin can connect Prowlarr and a Download Client
        </span>.
      </p>

      <p :if={@queue == []} id="queue-empty" class="text-sm text-base-content/60">
        Nothing in the queue. Search for an album from its artist's Discography.
      </p>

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
            <span class="font-medium break-words">{download.title}</span>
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

  defp status_text(%{status: :queued}), do: "Queued"
  defp status_text(%{status: :downloading, client_status: "stalledDL"}), do: "Stalled"
  defp status_text(%{status: :downloading, progress: p}) when p >= 0.99, do: "Finishing"
  defp status_text(%{status: :downloading}), do: "Downloading"
  defp status_text(%{status: :paused}), do: "Paused"
  defp status_text(%{status: :completed}), do: "Finished, waiting to be imported"
  defp status_text(%{status: :failed}), do: "Failed"

  defp status_class(:failed), do: "text-error"
  defp status_class(:completed), do: "text-success"
  defp status_class(_), do: nil

  defp eta(seconds) when seconds < 60, do: "#{seconds} s"
  defp eta(seconds) when seconds < 3600, do: "#{div(seconds, 60)} min"
  defp eta(seconds), do: "#{div(seconds, 3600)} h #{rem(div(seconds, 60), 60)} min"
end
