defmodule CantellaWeb.Catalogue.AlbumLive do
  @moduledoc """
  Overview of a Release Group you hold more than one edition of: pick an
  edition. A single held edition redirects straight to that Release.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents
  import CantellaWeb.IssuesComponents

  alias Cantella.Catalogue
  alias Cantella.Catalogue.ReleaseMerge

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket), do: Cantella.Catalogue.Grouping.subscribe()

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
         |> assign(
           can_edit: Cantella.Authorization.can?(socket.assigns.current_scope, :edit_library),
           ticked: MapSet.new(),
           merge: nil
         )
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

  @impl true
  def handle_event("tick", %{"id" => id}, socket) do
    ticked = socket.assigns.ticked

    ticked =
      if MapSet.member?(ticked, id), do: MapSet.delete(ticked, id), else: MapSet.put(ticked, id)

    {:noreply, assign(socket, ticked: ticked, merge: nil)}
  end

  def handle_event("merge-preview", _params, socket) do
    case ReleaseMerge.plan_many(
           socket.assigns.current_scope,
           MapSet.to_list(socket.assigns.ticked)
         ) do
      {:ok, merge} -> {:noreply, assign(socket, :merge, merge)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, problem(reason))}
    end
  end

  def handle_event("merge-cancel", _params, socket), do: {:noreply, assign(socket, :merge, nil)}

  def handle_event("merge-confirm", _params, %{assigns: %{merge: %{} = merge}} = socket) do
    case ReleaseMerge.merge_many(socket.assigns.current_scope, merge) do
      :ok ->
        {:noreply,
         socket
         |> assign(merge: nil, ticked: MapSet.new())
         |> put_flash(
           :info,
           "Merging: the tags are being written. This page updates when the editions have joined."
         )}

      _ ->
        {:noreply, put_flash(socket, :error, "That couldn't be merged.")}
    end
  end

  defp problem(:too_few), do: "Tick at least two editions to merge."
  defp problem(:different_artists), do: "They have to be by the same artist."

  defp problem(:no_id),
    do: "None of them has a MusicBrainz release ID to share, so link one to MusicBrainz first."

  defp problem(:unchanged), do: "Their files already agree, so there's nothing to merge."
  defp problem(_), do: "That couldn't be merged."

  # A fix made in one of the Issues lists: look again, so the others agree.
  @impl true
  def handle_info(:issues_changed, socket), do: {:noreply, load_issues(socket)}

  # Editions were regrouped, perhaps by a merge finishing: look again.
  def handle_info({:release_groups, :changed}, socket) do
    case Catalogue.get_album(socket.assigns.current_scope, socket.assigns.group.id) do
      {:ok, %{releases: [release]}} ->
        {:noreply, push_navigate(socket, to: ~p"/releases/#{release.id}")}

      {:ok, %{releases: releases}} when releases != [] ->
        {:noreply, assign(socket, releases: releases, ticked: MapSet.new(), merge: nil)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_info(_other, socket), do: {:noreply, socket}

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

      <div :if={@can_edit and length(@releases) > 1} id="merge-editions" class="mt-6 space-y-2">
        <p class="text-sm text-muted">
          One album catalogued as two editions by mistake? Tick the ones that are really the
          same release and merge them.
        </p>
        <button
          id="merge-ticked"
          phx-click="merge-preview"
          disabled={MapSet.size(@ticked) < 2}
          class="btn btn-sm btn-primary"
        >
          Merge the {MapSet.size(@ticked)} ticked editions into one…
        </button>
        <div :if={@merge} id="merge-preview" class="alert text-sm">
          <div class="space-y-2">
            <p>
              They become one release, “{@merge.keep.title}”. Their files are retagged with
              its MusicBrainz album ID:
            </p>
            <ul class="list-disc pl-5">
              <li :for={m <- @merge.merges}>
                {m.files} {if m.files == 1, do: "file", else: "files"} of “{m.drop.title}”
              </li>
            </ul>
            <p class="text-muted">You can undo it from the tag changes.</p>
            <div class="flex gap-2">
              <button id="merge-confirm" phx-click="merge-confirm" class="btn btn-sm btn-primary">
                Merge and write the tags
              </button>
              <button phx-click="merge-cancel" class="btn btn-sm btn-ghost">Cancel</button>
            </div>
          </div>
        </div>
      </div>

      <div id="album-editions" class="mt-6 space-y-2">
        <div :for={release <- Enum.reject(@releases, & &1.box_set_id)} class="flex items-center gap-3">
          <input
            :if={@can_edit and length(@releases) > 1}
            type="checkbox"
            id={"tick-#{release.id}"}
            aria-label={"Tick #{edition_line(release)}"}
            checked={MapSet.member?(@ticked, release.id)}
            phx-click="tick"
            phx-value-id={release.id}
            class="checkbox"
          />
          <.link
            id={"album-edition-#{release.id}"}
            navigate={~p"/releases/#{release.id}"}
            class="flex flex-1 gap-4 rounded-box border border-base-300/70 bg-base-200/30 p-3 transition-colors hover:border-base-content/25 hover:bg-base-200/60"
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
      </div>

      <section
        :if={(boxed = Cantella.BoxSets.holding_album(@group.id)) != []}
        id="album-box-sets"
        class="mt-6 space-y-1 text-sm"
      >
        <h2 class="font-semibold">
          {if Enum.all?(@releases, & &1.box_set_id),
            do: "You have this only in a box set",
            else: "Also in a box set"}
        </h2>
        <p :for={{box, release_id} <- boxed}>
          <.link navigate={~p"/box-sets/#{box.id}"} class="link">{box.name}</.link>
          · <.link navigate={~p"/releases/#{release_id}"} class="link">its copy of the album</.link>
        </p>
      </section>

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
