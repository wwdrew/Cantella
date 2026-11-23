defmodule CantellaWeb.Catalogue.AlbumLive do
  @moduledoc """
  Overview of a Release Group you hold more than one edition of: pick an
  edition. A single held edition redirects straight to that Release.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents
  import CantellaWeb.IssuesComponents

  alias Cantella.Catalogue

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Catalogue.get_album(socket.assigns.current_scope, id) do
      {:ok, %{releases: [release]}} ->
        {:ok, push_navigate(socket, to: ~p"/releases/#{release.id}")}

      {:ok, %{group: group, releases: releases}} when releases != [] ->
        {:ok,
         socket
         |> assign(:page_title, group.title)
         |> assign(:group, group)
         |> assign(:releases, releases)
         |> assign(:issues, nil)
         |> load_issues()}

      {:ok, %{releases: []}} ->
        {:ok,
         socket
         |> put_flash(:error, "Nothing of that album is in the library.")
         |> push_navigate(to: ~p"/releases")}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That album isn't in the catalogue.")
         |> push_navigate(to: ~p"/releases")}
    end
  end

  # What needs fixing across its editions, worked out after the page shows.
  defp load_issues(socket) do
    if connected?(socket) do
      scope = socket.assigns.current_scope
      ids = Enum.map(socket.assigns.releases, & &1.id)
      # Earlier results stay up while looking again.
      socket
      |> assign(
        :issues,
        if(is_list(socket.assigns.issues), do: socket.assigns.issues, else: :loading)
      )
      |> start_async(:issues, fn -> Cantella.Issues.by_release(scope, ids) end)
    else
      socket
    end
  end

  @impl true
  def handle_async(:issues, {:ok, {:ok, issues}}, socket),
    do: {:noreply, assign(socket, :issues, issues)}

  def handle_async(:issues, _failed, socket), do: {:noreply, assign(socket, :issues, :failed)}

  # A fix made in one of the Issues lists: look again, so the others agree.
  @impl true
  def handle_info(:issues_changed, socket), do: {:noreply, load_issues(socket)}

  @impl true
  def render(%{group: _} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <section id="album-hero" class="space-y-2">
        <p class="text-xs font-semibold uppercase tracking-wider text-muted">Album</p>
        <h1 class="text-3xl font-semibold tracking-tight sm:text-4xl">{@group.title}</h1>
        <p class="text-base-content/80">
          <.link
            :if={@group.artist}
            navigate={~p"/artists/#{@group.artist.id}"}
            class="font-medium hover:underline"
          >
            {@group.artist.name}
          </.link>
          <span :if={!@group.artist}>Unknown artist</span>
          <span :if={@group.year} class="text-muted">· {@group.year}</span>
          <span class="text-muted">
            · {ngettext("1 edition", "%{count} editions", length(@releases))}
          </span>
        </p>
      </section>

      <div id="album-editions" class="mt-6 space-y-2">
        <.link
          :for={release <- @releases}
          id={"album-edition-#{release.id}"}
          navigate={~p"/releases/#{release.id}"}
          class="flex gap-4 rounded-box border border-base-300/70 bg-base-200/30 p-3 transition-colors hover:border-base-content/25 hover:bg-base-200/60"
        >
          <.cover
            hash={release.artwork_hash}
            alt={release.title}
            file_types={release.file_types}
            linked={release.linked}
            class="size-20 shrink-0 cover-lift sm:size-24"
          />
          <div class="min-w-0 flex-1 space-y-1">
            <p class="truncate text-sm font-medium">{edition_line(release)}</p>
            <p :if={release.file_types != []} class="truncate text-xs text-muted">
              {Enum.map_join(release.file_types, ", ", &CantellaWeb.Format.file_type/1)}
            </p>
          </div>
        </.link>
      </div>

      <div class="mt-10">
        <.live_component
          module={CantellaWeb.Catalogue.BulkFieldsComponent}
          id="album-fields"
          title="Across every edition"
          scope={@current_scope}
          subject={{:album, @group.id}}
          show_ok={false}
        />
      </div>

      <section class="mt-8 space-y-3">
        <h2 :if={is_list(@issues) and @issues != []} class="font-semibold">
          {ngettext("1 edition needs fixing", "%{count} editions need fixing", length(@issues))}
        </h2>
        <.release_issues
          id="album-issues"
          scope={@current_scope}
          entries={@issues}
          none="Nothing to fix on any edition."
        />
      </section>
    </Layouts.app>
    """
  end

  # Redirecting mounts never render.
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
    </Layouts.app>
    """
  end
end
