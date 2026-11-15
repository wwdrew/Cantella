defmodule SongOrbitWeb.Renaming.RenamesLive do
  @moduledoc "Every Rename, newest first, with how each went."
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.CatalogueComponents, only: [pagination: 1, page_param: 1]
  import SongOrbitWeb.RenamingComponents

  alias SongOrbit.Renaming
  alias SongOrbitWeb.Format

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, :page_title, "Rename History")}

  @impl true
  def handle_params(params, _uri, socket) do
    {:ok, result} = Renaming.list(socket.assigns.current_scope, page: page_param(params))
    {:noreply, assign(socket, result)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Rename History
        <:subtitle>Every time SongOrbit renamed files to their Naming Pattern.</:subtitle>
      </.header>

      <p :if={@entries == []} id="renames-empty" class="text-sm text-base-content/60">
        No renames yet. Choose "Rename files…" on a Release to start.
      </p>

      <ol
        :if={@entries != []}
        id="renames"
        class="divide-y divide-base-300 rounded-box border border-base-300"
      >
        <li :for={rename <- @entries} id={"rename-#{rename.id}"}>
          <.link
            navigate={~p"/renames/#{rename.id}"}
            class="flex flex-wrap items-center gap-3 px-4 py-2.5 text-sm hover:bg-base-200"
          >
            <.rename_kind rename={rename} />
            <div class="min-w-0 flex-1">
              <p class="truncate font-medium">{rename.summary}</p>
              <p class="text-xs text-base-content/60">
                {Format.datetime(rename.inserted_at)} · {(rename.user && rename.user.username) ||
                  "SongOrbit"}
                <span :if={rename.status == :interrupted} class="text-warning">· interrupted</span>
              </p>
            </div>
            <span class="text-xs text-base-content/70">{rename_counts(rename)}</span>
          </.link>
        </li>
      </ol>

      <.pagination page={@page} total_pages={@total_pages} path={&~p"/renames?#{[page: &1]}"} />
    </Layouts.app>
    """
  end
end
