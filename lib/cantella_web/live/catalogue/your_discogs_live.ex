defmodule CantellaWeb.Catalogue.YourDiscogsLive do
  @moduledoc """
  Your Discogs (#26): the User's own collection and wantlist, each item
  compared with the library. The collection shows what isn't ripped
  first; both narrow by status, and the collection by folder.
  """
  use CantellaWeb, :live_view

  alias Cantella.Discogs
  alias Cantella.Discogs.Collection
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Discogs.subscribe()
    {:ok, assign(socket, :page_title, "Your Discogs")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    list = if params["list"] == "wantlist", do: "wantlist", else: "collection"

    status =
      case params["status"] do
        "edition" -> :edition
        "album" -> :album
        "none" -> :none
        _ -> nil
      end

    folder = if list == "collection" and params["folder"] not in [nil, ""], do: params["folder"]

    {:noreply, socket |> assign(list: list, status: status, folder: folder) |> load()}
  end

  @impl true
  def handle_info({:discogs, :changed}, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("refresh", _params, socket) do
    :ok = Collection.refresh_now(socket.assigns.current_scope)
    {:noreply, load(socket)}
  end

  def handle_event("folder", %{"folder" => folder}, socket) do
    {:noreply, push_patch(socket, to: list_path(socket.assigns, folder: folder))}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope
    %{list: list, status: status, folder: folder} = socket.assigns
    account = Collection.account(scope)

    assign(socket,
      account: account,
      rows:
        if(account,
          do: Collection.items(scope, list, %{status: status, folder: folder}),
          else: []
        ),
      counts: if(account, do: Collection.counts(scope, list), else: %{}),
      folders: if(account && list == "collection", do: Collection.folders(scope), else: [])
    )
  end

  defp list_path(assigns, changes) do
    params =
      %{list: assigns.list, status: assigns.status, folder: assigns.folder}
      |> Map.merge(Map.new(changes))
      |> Enum.reject(fn {k, v} -> v in [nil, ""] or {k, v} == {:list, "collection"} end)

    ~p"/your-discogs?#{params}"
  end

  # The status filter's wording for the list.
  defp status_name("collection", :edition), do: "Ripped"
  defp status_name("collection", :album), do: "Another edition"
  defp status_name("collection", :none), do: "Not ripped"
  defp status_name("wantlist", :edition), do: "Already have it"
  defp status_name("wantlist", :album), do: "Another edition"
  defp status_name("wantlist", :none), do: "Not in your library"

  defp badge(:edition), do: "badge-success"
  defp badge(:album), do: "badge-info"
  defp badge(:none), do: "badge-ghost"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Browse" icon="hero-circle-stack">
        Your Discogs
        <:subtitle :if={@account}>
          {@account.account.username} · {if @account.account.refreshed_at,
            do: "fetched #{Format.datetime(@account.account.refreshed_at)}",
            else: "not fetched yet"}
        </:subtitle>
        <:actions :if={@account}>
          <span
            :if={@account.fetching}
            id="your-discogs-fetching"
            class="text-sm text-muted"
          >
            Fetching from Discogs…
          </span>
          <button
            :if={!@account.fetching}
            id="your-discogs-refresh"
            phx-click="refresh"
            class="btn btn-sm"
          >
            Refresh now
          </button>
        </:actions>
      </.header>

      <p :if={!@account} id="your-discogs-none" class="text-sm text-muted">
        Give your Discogs username in
        <.link navigate={~p"/settings/you"} class="link">Your settings</.link>
        to compare your collection and wantlist with the library.
      </p>

      <div :if={@account} class="space-y-4">
        <p
          :if={@account.account.problem in ["private", "collection_private", "wantlist_private"]}
          id="your-discogs-private"
          class="text-sm text-warning"
        >
          Some of {@account.account.username}'s lists are private on Discogs, so Cantella can't read them.
        </p>
        <p
          :if={@account.account.problem == "not_found"}
          id="your-discogs-not-found"
          class="text-sm text-warning"
        >
          Discogs doesn't know the username {@account.account.username}.
          <.link navigate={~p"/settings/you"} class="link">Change it</.link>
        </p>

        <.tabs class={nil}>
          <:tab
            id="your-discogs-tab-collection"
            patch={~p"/your-discogs"}
            active={@list == "collection"}
          >
            Collection <span class="tabular-nums opacity-70">{@account.collection}</span>
          </:tab>
          <:tab
            id="your-discogs-tab-wantlist"
            patch={~p"/your-discogs?list=wantlist"}
            active={@list == "wantlist"}
          >
            Wantlist <span class="tabular-nums opacity-70">{@account.wantlist}</span>
          </:tab>
        </.tabs>

        <div class="flex flex-wrap items-center gap-2">
          <.link
            id="your-discogs-status-all"
            patch={list_path(assigns, status: nil)}
            class={["btn btn-xs", if(@status == nil, do: "btn-primary", else: "btn-ghost")]}
          >
            Everything
          </.link>
          <.link
            :for={status <- [:none, :album, :edition]}
            id={"your-discogs-status-#{status}"}
            patch={list_path(assigns, status: status)}
            class={["btn btn-xs", if(@status == status, do: "btn-primary", else: "btn-ghost")]}
          >
            {status_name(@list, status)}
            <span class="tabular-nums opacity-70">{@counts[status]}</span>
          </.link>

          <form :if={@folders != []} id="your-discogs-folder" phx-change="folder" class="ml-auto">
            <select name="folder" class="select select-xs">
              <option value="">Every folder</option>
              <option :for={folder <- @folders} value={folder} selected={folder == @folder}>
                {folder}
              </option>
            </select>
          </form>
        </div>

        <.empty :if={@rows == []} id="your-discogs-empty">
          Nothing here.
        </.empty>

        <ul id="your-discogs-items" class="divide-y divide-base-300">
          <li
            :for={row <- @rows}
            id={"your-discogs-#{row.item.discogs_release_id}"}
            data-status={row.status}
            class="flex gap-3 py-3"
          >
            <img
              :if={row.item.thumb}
              src={row.item.thumb}
              alt=""
              class="size-14 shrink-0 rounded object-cover"
              loading="lazy"
            />
            <div :if={!row.item.thumb} class="size-14 shrink-0 rounded bg-base-300"></div>
            <div class="min-w-0 flex-1 space-y-1">
              <div class="flex flex-wrap items-baseline gap-x-2">
                <span class="font-medium">{row.item.title}</span>
                <a
                  href={"https://www.discogs.com/release/#{row.item.discogs_release_id}"}
                  target="_blank"
                  rel="noopener"
                  class="self-center text-faint hover:text-base-content"
                  title="Open on Discogs"
                  aria-label="Open on Discogs"
                >
                  <.icon name="hero-arrow-up-right-mini" class="size-3.5" />
                </a>
                <span :if={row.item.artist} class="text-sm text-subtle">
                  {row.item.artist}
                </span>
              </div>
              <div class="text-xs text-muted">
                {[row.item.formats, row.item.year] |> Enum.reject(&is_nil/1) |> Enum.join(" · ")}
                <span :if={row.item.copies > 1} class="font-medium">· ×{row.item.copies}</span>
                <span :if={row.item.folders != []}>· {Enum.join(row.item.folders, ", ")}</span>
              </div>
              <p :if={row.item.notes} class="text-xs italic text-subtle">
                {row.item.notes}
              </p>
              <div class="flex flex-wrap items-center gap-2 text-xs">
                <span class={["badge badge-sm", badge(row.status)]}>
                  {Collection.status_label(row.item, row.status)}
                </span>
                <.link
                  :for={release <- Enum.take(row.releases, 3)}
                  navigate={~p"/releases/#{release.id}"}
                  class="link"
                >
                  {release.title}{if release.year, do: " (#{release.year})"}
                </.link>
              </div>
            </div>
          </li>
        </ul>
      </div>
    </Layouts.app>
    """
  end
end
