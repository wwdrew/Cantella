defmodule SongOrbitWeb.Library.AudioFilesLive do
  use SongOrbitWeb, :live_view

  alias SongOrbit.Library
  alias SongOrbitWeb.Format

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :page_title, "Files")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    page =
      case Integer.parse(params["page"] || "1") do
        {n, ""} -> n
        _ -> 1
      end

    {:ok, result} = Library.list_audio_files(socket.assigns.current_scope, page: page)

    {:noreply,
     socket
     |> assign(Map.take(result, [:page, :total_pages, :total]))
     |> stream(:files, result.entries, reset: true)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Files
        <:subtitle>
          {ngettext("1 Audio File", "%{count} Audio Files", @total)} across all Storage Roots.
        </:subtitle>
      </.header>

      <p :if={@total == 0} id="files-empty" class="text-sm text-base-content/70">
        No Audio Files yet. Scan a Storage Root to find them.
      </p>

      <.table :if={@total > 0} id="files" rows={@streams.files}>
        <:col :let={{_id, file}} label="Path">
          <.link
            navigate={~p"/library/files/#{file.id}"}
            class={[
              "font-mono text-xs hover:underline",
              file.missing_since && "line-through opacity-60"
            ]}
          >
            {file.relative_path}
          </.link>
          <span :if={file.missing_since} class="ml-1 text-xs text-warning">missing</span>
        </:col>
        <:col :let={{_id, file}} label="Root">{file.storage_root.name}</:col>
        <:col :let={{_id, file}} label="Format">{format_label(file.format)}</:col>
        <:col :let={{_id, file}} label="Length">
          <span class="tabular-nums">{Format.duration(file.duration_ms)}</span>
        </:col>
        <:col :let={{_id, file}} label="Size">
          <span class="tabular-nums">{Format.size(file.size)}</span>
        </:col>
      </.table>

      <nav :if={@total_pages > 1} id="pagination" class="flex items-center justify-between text-sm">
        <.link
          :if={@page > 1}
          id="prev-page"
          patch={~p"/library/files?page=#{@page - 1}"}
          class="btn btn-sm"
        >
          Previous
        </.link>
        <span class="mx-auto text-base-content/70">Page {@page} of {@total_pages}</span>
        <.link
          :if={@page < @total_pages}
          id="next-page"
          patch={~p"/library/files?page=#{@page + 1}"}
          class="btn btn-sm"
        >
          Next
        </.link>
      </nav>
    </Layouts.app>
    """
  end

  defp format_label(:flac), do: "FLAC"
  defp format_label(:mp3), do: "MP3"
  defp format_label(:m4a), do: "M4A"
end
