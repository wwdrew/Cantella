defmodule SongOrbitWeb.Tagging.TagHistoryLive do
  @moduledoc "Every Tag Change, newest first: edits, undos, restores and edits from other tools."
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.CatalogueComponents, only: [pagination: 1, page_param: 1]
  import SongOrbitWeb.TaggingComponents, only: [change_kind: 1]

  alias SongOrbit.Tagging
  alias SongOrbitWeb.Format

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, :page_title, "Tag History")}

  @impl true
  def handle_params(params, _uri, socket) do
    filter = if params["filter"] == "unwritten", do: :unwritten

    {:ok, result} =
      Tagging.list_changes(socket.assigns.current_scope, page: page_param(params), filter: filter)

    {:noreply, socket |> assign(:filter, filter) |> assign(result)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Tag History
        <:subtitle>Every change to your files' tags, from SongOrbit or from other tools.</:subtitle>
      </.header>

      <nav class="flex gap-2 text-sm">
        <.link
          patch={~p"/tags/history"}
          id="filter-all"
          class={["btn btn-sm", !@filter && "btn-active"]}
        >
          All
        </.link>
        <.link
          patch={~p"/tags/history?filter=unwritten"}
          id="filter-unwritten"
          class={["btn btn-sm", @filter && "btn-active"]}
        >
          Not in their files yet
        </.link>
      </nav>

      <p :if={@entries == []} id="history-empty" class="text-sm text-base-content/60">
        {if @filter, do: "Every change has reached its files.", else: "No tag changes yet."}
      </p>

      <ol
        :if={@entries != []}
        id="tag-changes"
        class="divide-y divide-base-300 rounded-box border border-base-300"
      >
        <li :for={change <- @entries} id={"change-#{change.id}"}>
          <.link
            navigate={~p"/tags/changes/#{change.id}"}
            class="flex flex-wrap items-center gap-3 px-4 py-2.5 text-sm hover:bg-base-200"
          >
            <.change_kind change={change} />
            <div class="min-w-0 flex-1">
              <p class="truncate font-medium">{change.summary}</p>
              <p class="text-xs text-base-content/60">
                {Format.datetime(change.inserted_at)} · {who(change)}
              </p>
            </div>
            <span class="text-xs text-base-content/70">{counts(change)}</span>
          </.link>
        </li>
      </ol>

      <.pagination
        page={@page}
        total_pages={@total_pages}
        path={&~p"/tags/history?#{[filter: @filter, page: &1]}"}
      />
    </Layouts.app>
    """
  end

  defp who(%{kind: :outside_edit}), do: "outside SongOrbit"
  defp who(%{user: %{username: name}}), do: name
  defp who(_change), do: "SongOrbit"

  defp counts(change) do
    change.files
    |> Enum.frequencies_by(& &1.status)
    |> Enum.sort()
    |> Enum.map_join(" · ", fn {status, n} -> "#{n} #{status}" end)
  end
end
