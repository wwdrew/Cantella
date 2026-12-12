defmodule CantellaWeb.Library.AudioFilesLive do
  use CantellaWeb, :live_view

  alias Cantella.Library
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @filters %{
    "missing" => :missing,
    "unreadable" => :unreadable,
    "no_snapshot" => :no_snapshot,
    "audio_changed" => :audio_changed,
    "damaged_audio" => :damaged_audio,
    "possible_moves" => :possible_moves,
    "duplicates" => :duplicates,
    "misplaced" => :misplaced,
    "not_in_album" => :not_in_album
  }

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

    filter = Map.get(@filters, params["filter"])

    search = String.trim(params["q"] || "")

    {:ok, result} =
      Library.list_audio_files(socket.assigns.current_scope,
        page: page,
        filter: filter,
        search: if(search != "", do: search)
      )

    {:noreply,
     socket
     |> assign(:filter, filter)
     |> assign(:search, search)
     |> assign(Map.take(result, [:page, :total_pages, :total]))
     |> stream(:files, result.entries, reset: true)}
  end

  @impl true
  def handle_event("search", %{"q" => q}, socket) do
    {:noreply, push_patch(socket, to: page_path(socket.assigns.filter, String.trim(q), 1))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Files" icon="hero-document">
        Files
        <:subtitle>
          <span :if={!@filter and @search == ""}>
            {ngettext("1 Audio File", "%{count} Audio Files", @total)} across all Storage Roots.
          </span>
          <span :if={!@filter and @search != ""} id="files-search-count">
            {ngettext("1 Audio File", "%{count} Audio Files", @total)} match “{@search}” ·
            <.link patch={~p"/library/files"} class="link">Clear search</.link>
          </span>
          <span :if={@filter} id="files-filter">
            {filter_text(@filter, @total)} ·
            <.link patch={~p"/library/files"} class="link">Show all</.link>
          </span>
        </:subtitle>
        <:actions>
          <.link navigate={~p"/renames"} id="rename-history" class="btn btn-sm btn-ghost">
            <.icon name="hero-clock" class="size-4" /> Rename history
          </.link>
          <.link navigate={~p"/recycle-bin"} id="files-recycle-bin" class="btn btn-sm btn-ghost">
            <.icon name="hero-trash" class="size-4" /> Recycle Bin
          </.link>
        </:actions>
      </.header>

      <form id="files-search" phx-change="search" phx-submit="search" class="max-w-md">
        <input
          type="search"
          name="q"
          value={@search}
          placeholder="Search file paths: artist, album, track…"
          phx-debounce="300"
          aria-label="Search file paths"
          class="input input-sm w-full"
        />
      </form>

      <p
        :if={@total == 0 && !@filter && @search != ""}
        id="files-no-match"
        class="text-sm text-subtle"
      >
        No Audio Files match “{@search}”.
      </p>
      <p :if={@total == 0 && !@filter && @search == ""} id="files-empty" class="text-sm text-subtle">
        No Audio Files yet. Scan a Storage Root to find them.
      </p>

      <p :if={@total == 0 && @filter} id="files-filter-empty" class="text-sm text-subtle">
        Nothing here now. <.link patch={~p"/library/files"} class="link">Show all files</.link>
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
          <span
            :if={@filter == :not_in_album}
            id={"not-in-album-reason-#{file.id}"}
            class="ml-1 text-xs text-subtle"
          >
            {Cantella.Library.Attention.not_in_album_reason(file)}
          </span>
        </:col>
        <:col :let={{_id, file}} label="Root">{file.storage_root.name}</:col>
        <:col :let={{_id, file}} label="Format">{Format.format(file.format)}</:col>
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
          patch={page_path(@filter, @search, @page - 1)}
          class="btn btn-sm"
        >
          Previous
        </.link>
        <span class="mx-auto text-subtle">Page {@page} of {@total_pages}</span>
        <.link
          :if={@page < @total_pages}
          id="next-page"
          patch={page_path(@filter, @search, @page + 1)}
          class="btn btn-sm"
        >
          Next
        </.link>
      </nav>
    </Layouts.app>
    """
  end

  defp filter_text(:missing, n),
    do: ngettext("1 missing Audio File", "%{count} missing Audio Files", n)

  defp filter_text(:unreadable, n),
    do: ngettext("1 unreadable Audio File", "%{count} unreadable Audio Files", n)

  defp filter_text(:audio_changed, n),
    do:
      ngettext(
        "1 Audio File whose audio changed",
        "%{count} Audio Files whose audio changed",
        n
      )

  defp filter_text(:damaged_audio, n),
    do:
      ngettext(
        "1 Audio File that failed its integrity check",
        "%{count} Audio Files that failed their integrity check",
        n
      )

  defp filter_text(:duplicates, n),
    do: ngettext("1 Duplicate", "%{count} Duplicates", n)

  defp filter_text(:misplaced, n),
    do:
      ngettext(
        "1 Audio File in a library that doesn't hold its kind",
        "%{count} Audio Files in libraries that don't hold their kind",
        n
      )

  defp filter_text(:not_in_album, n),
    do:
      ngettext(
        "1 Audio File in no album",
        "%{count} Audio Files in no album",
        n
      )

  defp filter_text(:possible_moves, n),
    do: ngettext("1 possible move", "%{count} possible moves", n)

  defp filter_text(:no_snapshot, n),
    do:
      ngettext(
        "1 Audio File without a Tag Snapshot",
        "%{count} Audio Files without a Tag Snapshot",
        n
      )

  defp page_path(filter, search, page) do
    query =
      [filter: filter, q: if(search != "", do: search), page: if(page > 1, do: page)]
      |> Enum.reject(fn {_, v} -> is_nil(v) end)

    ~p"/library/files?#{query}"
  end
end
