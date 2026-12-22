defmodule CantellaWeb.Catalogue.RenameAllLive do
  @moduledoc """
  Every Release whose files aren't named by the Naming Pattern, renamed in
  one go after one confirm. Each is its own Rename, undone from Rename
  History like any other.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents
  import CantellaWeb.WorklistComponents

  alias Cantella.Renaming.Bulk

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(page_title: "Rename to the pattern", rows: nil, held: 0, confirm?: false)
     |> start_async(:rows, fn -> elem(Bulk.needing(scope), 1) end)}
  end

  @impl true
  def handle_async(:rows, {:ok, %{ready: rows, held: held}}, socket),
    do: {:noreply, assign(socket, rows: rows, held: held)}

  def handle_async(:rows, _failed, socket), do: {:noreply, assign(socket, :rows, :failed)}

  @impl true
  def handle_event("ask", _params, socket), do: {:noreply, assign(socket, :confirm?, true)}
  def handle_event("cancel", _params, socket), do: {:noreply, assign(socket, :confirm?, false)}

  def handle_event("rename-all", _params, socket) do
    ids = Enum.map(socket.assigns.rows, & &1.release.id)
    {:ok, started} = Bulk.start(socket.assigns.current_scope, ids)

    {:noreply,
     socket
     |> assign(rows: [], confirm?: false)
     |> put_flash(
       :info,
       "Renaming #{ngettext("1 release", "%{count} releases", started)} in the background. Each can be undone from Rename History."
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:rename} />
      <.header eyebrow="Manage" icon="hero-folder-arrow-down">
        Rename to the pattern
      </.header>

      <.help_panel
        id="rename-help"
        steps={[
          "Each release below has finished its file and tag checks, and its files are named differently from what your Naming Pattern gives.",
          "Look down the list. Each line shows one file's old and new path.",
          "Press the button to rename all of them. Each release is one rename you can undo."
        ]}
        note="This renames files on disk. Every rename can be undone from Rename History."
      >
        Your Naming Pattern says where each file should live and what it should be called. These
        releases have files that are somewhere else.
      </.help_panel>

      <p :if={@rows == nil} id="rename-loading" class="text-sm text-muted">
        <.icon name="hero-arrow-path" class="size-4 motion-safe:animate-spin" />
        Working out what each release would be renamed to… this takes a minute on a big library.
      </p>

      <p :if={@rows == :failed} id="rename-failed" class="text-sm text-error">
        That didn't work. Reload to try again.
      </p>

      <p :if={@rows == []} id="rename-empty" class="text-sm text-muted">
        Nothing is ready to rename. {if @held > 0,
          do:
            "The #{@held} releases that don't match the pattern still have tag or file problems to settle first."}
      </p>

      <p
        :if={is_list(@rows) and @rows != [] and @held > 0}
        id="rename-held"
        class="text-sm text-muted"
      >
        {ngettext("1 more release doesn't", "%{count} more releases don't", @held)} match the pattern but
        still {ngettext("has", "have", @held)} tag or file problems to settle first, so {ngettext(
          "it isn't",
          "they aren't",
          @held
        )} listed. Names are built from the tags, so those wait.
      </p>

      <section :if={is_list(@rows) and @rows != []} id="rename-all" class="panel space-y-2">
        <p class="font-medium">
          {ngettext("1 release has", "%{count} releases have", length(@rows))} files to rename ({Enum.sum(
            Enum.map(@rows, &length(&1.plan.files))
          )} files in all).
        </p>
        <button
          :if={!@confirm?}
          id="rename-all-ask"
          type="button"
          phx-click="ask"
          class="btn btn-sm btn-primary"
        >
          Rename all of them
        </button>
        <div :if={@confirm?} id="rename-all-confirm" class="flex flex-wrap items-center gap-2">
          <span class="text-sm">
            Rename {Enum.sum(Enum.map(@rows, &length(&1.plan.files)))} files now? Each release
            is one rename you can undo.
          </span>
          <button
            id="rename-all-yes"
            type="button"
            phx-click="rename-all"
            class="btn btn-sm btn-primary"
          >
            Yes, rename them
          </button>
          <button id="rename-all-no" type="button" phx-click="cancel" class="btn btn-sm">
            Cancel
          </button>
        </div>
      </section>

      <ul :if={is_list(@rows)} id="rename-rows" class="space-y-2">
        <li :for={row <- @rows} id={"rename-row-#{row.release.id}"} class="panel space-y-1">
          <p>
            <.link navigate={~p"/releases/#{row.release.id}"} class="link font-medium">
              {row.release.title}
            </.link>
            <span :if={row.release.artist} class="text-sm text-muted">
              by {row.release.artist.name}
            </span>
            <span class="text-sm text-muted">· {length(row.plan.files)} files</span>
          </p>
          <p class="break-all text-xs text-muted">
            {hd(row.plan.files).from} → {hd(row.plan.files).to}
          </p>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
