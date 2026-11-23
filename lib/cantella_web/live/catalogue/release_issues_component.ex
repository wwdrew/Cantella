defmodule CantellaWeb.Catalogue.ReleaseIssuesComponent do
  @moduledoc """
  One Release's issues, fixed where they're shown: its artwork, title and
  what sets the edition apart, then every problem it has, one line each.
  Its own fields are fixed in place (`BulkFieldsComponent`); waiting tag
  changes, file names and ReplayGain each have a fix in their line,
  previewed before anything is written. A fix running in the background
  shows as such, and the card looks again until it's done.
  """
  use CantellaWeb, :live_component

  import CantellaWeb.CatalogueComponents, only: [cover: 1, edition_line: 1]

  alias Cantella.{Issues, Renaming, Tagging}

  # How long a fix is shown as running before the card stops looking.
  @max_looks 60

  @impl true
  def mount(socket),
    do: {:ok, assign(socket, open: nil, rename: nil, busy: %{}, looks: 0, error: nil)}

  @impl true
  def update(%{look_again: true}, socket), do: {:ok, look_again(socket)}

  def update(assigns, socket) do
    {:ok, socket |> assign(assigns) |> assign_new(:header, fn -> true end)}
  end

  defp look_again(socket) do
    %{scope: scope, entry: %{release: release}} = socket.assigns
    start_async(socket, :entry, fn -> Issues.by_release(scope, [release.id]) end)
  end

  @impl true
  def handle_async(:entry, {:ok, {:ok, entries}}, socket) do
    entry =
      case entries do
        [entry] -> entry
        [] -> %{socket.assigns.entry | fields: [], problems: []}
      end

    counts = Map.new(entry.problems, &{&1.kind, &1.count})
    # A fix is done once its problem has gone or changed.
    busy = Map.filter(socket.assigns.busy, fn {kind, count} -> counts[kind] == count end)
    looks = socket.assigns.looks + 1

    if busy != %{} and looks < @max_looks, do: schedule(socket)

    {:noreply,
     assign(socket,
       entry: entry,
       busy: if(looks < @max_looks, do: busy, else: %{}),
       looks: looks
     )}
  end

  def handle_async(:entry, _failed, socket), do: {:noreply, socket}

  defp schedule(socket),
    do:
      send_update_after(
        self(),
        __MODULE__,
        %{id: socket.assigns.id, look_again: true},
        Application.get_env(:cantella, :bulk_fields_refresh_ms, 1_000)
      )

  # Started a fix for `kind`: show it running until its count moves.
  defp started(socket, kind) do
    count = Enum.find_value(socket.assigns.entry.problems, 0, &(&1.kind == kind && &1.count))
    schedule(socket)

    assign(socket,
      busy: Map.put(socket.assigns.busy, kind, count),
      looks: 0,
      open: nil,
      rename: nil,
      error: nil
    )
  end

  @impl true
  def handle_event("open", %{"kind" => kind}, socket) do
    kind = String.to_existing_atom(kind)
    socket = assign(socket, open: kind, error: nil)

    case kind do
      :file_names ->
        case Renaming.plan(socket.assigns.scope, socket.assigns.entry.release) do
          {:ok, plan} -> {:noreply, assign(socket, rename: plan)}
          {:error, _} -> {:noreply, assign(socket, error: "Its files can't be renamed now.")}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("close", _params, socket),
    do: {:noreply, assign(socket, open: nil, rename: nil)}

  def handle_event("write-waiting", _params, socket) do
    ids = waiting_ids(socket.assigns.entry.release.id)

    case Tagging.write_unwritten(socket.assigns.scope, ids) do
      {:ok, _} -> {:noreply, started(socket, :waiting_tags)}
      _ -> {:noreply, assign(socket, error: "They couldn't be written.")}
    end
  end

  def handle_event("discard-waiting", _params, socket) do
    ids = waiting_ids(socket.assigns.entry.release.id, :all)

    case Tagging.discard(socket.assigns.scope, ids) do
      {:ok, _} -> {:noreply, started(socket, :waiting_tags)}
      _ -> {:noreply, assign(socket, error: "They couldn't be discarded.")}
    end
  end

  def handle_event("rename", _params, socket) do
    %{scope: scope, entry: %{release: release}, rename: plan} = socket.assigns

    case plan && Renaming.create(scope, release, plan) do
      {:ok, _} -> {:noreply, started(socket, :file_names)}
      _ -> {:noreply, assign(socket, error: "They couldn't be renamed.")}
    end
  end

  def handle_event("write-replaygain", _params, socket) do
    case Cantella.ReplayGain.write(socket.assigns.scope, [socket.assigns.entry.release.id]) do
      :ok -> {:noreply, started(socket, :replaygain)}
      _ -> {:noreply, assign(socket, error: "It couldn't be written.")}
    end
  end

  defp waiting_ids(release_id, which \\ :ready) do
    for %{change_file: cf, ready?: ready?} <- Tagging.unwritten(release_id: release_id),
        which == :all or ready?,
        do: cf.id
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :release, assigns.entry.release)

    ~H"""
    <article id={@id} class={[@header && "panel", "space-y-2"]}>
      <header :if={@header} class="flex items-center gap-3">
        <.cover hash={@release.artwork_hash} alt={@release.title} class="size-14 shrink-0" />
        <div class="min-w-0 flex-1">
          <.link
            navigate={~p"/releases/#{@release.id}?tab=issues"}
            class="font-medium hover:underline"
          >
            {@release.title}
          </.link>
          <p class="truncate text-xs text-muted">{edition_line(@release)}</p>
        </div>
        <span
          :if={@entry.fields == [] and @entry.problems == []}
          class="flex items-center gap-1 text-sm text-success"
        >
          <.icon name="hero-check-circle-mini" class="size-4" /> All fixed
        </span>
      </header>

      <.live_component
        :if={@entry.fields != []}
        module={CantellaWeb.Catalogue.BulkFieldsComponent}
        id={"#{@id}-fields"}
        title={nil}
        scope={@scope}
        subject={{:release, @release.id}}
        rows={@entry.fields}
        show_ok={false}
      />

      <ul :if={@entry.problems != []} class="row-list text-sm">
        <li
          :for={problem <- @entry.problems}
          id={"#{@id}-#{problem.kind}"}
          data-kind={problem.kind}
          class="px-3 py-1.5"
        >
          <div class="flex min-h-8 items-center gap-2">
            <.icon
              name={
                if @busy[problem.kind], do: "hero-arrow-path", else: "hero-exclamation-triangle-mini"
              }
              class={[
                "size-4 shrink-0",
                if(@busy[problem.kind],
                  do: "text-primary motion-safe:animate-spin",
                  else: "text-warning"
                )
              ]}
            />
            <span class="min-w-0 flex-1">
              <span class="font-medium">{problem.count}</span> {problem.text}
            </span>
            <span
              :if={@busy[problem.kind]}
              id={"#{@id}-#{problem.kind}-busy"}
              class="text-xs text-muted"
            >
              {busy_text(problem.kind)}
            </span>
            <.problem_action
              :if={!@busy[problem.kind] and @open != problem.kind}
              kind={problem.kind}
              release={@release}
              myself={@myself}
              id={"#{@id}-#{problem.kind}-action"}
            />
          </div>

          <div
            :if={@open == :file_names and problem.kind == :file_names and !@busy[:file_names]}
            class="mt-1.5 space-y-2 pb-1 pl-6"
          >
            <details :if={@rename} id={"#{@id}-rename-preview"} class="text-xs" open>
              <summary class="cursor-pointer text-subtle">
                {ngettext("1 file moves", "%{count} files move", length(@rename.files))}
                <span :if={@rename.skipped != []} class="text-warning">
                  · {length(@rename.skipped)} stay where they are
                </span>
              </summary>
              <ul class="mt-1 max-h-48 space-y-0.5 overflow-y-auto font-mono">
                <li :for={entry <- @rename.files}>
                  <span class="text-muted">{entry.from}</span> → {entry.to}
                </li>
                <li :for={entry <- @rename.skipped} class="text-warning">
                  {entry.from} · <span class="font-sans">{entry.reason}</span>
                </li>
              </ul>
            </details>
            <div class="flex items-center gap-2">
              <button
                :if={@rename && @rename.files != []}
                id={"#{@id}-rename-go"}
                phx-click="rename"
                phx-target={@myself}
                class="btn btn-xs btn-primary"
              >
                {ngettext("Rename 1 file", "Rename %{count} files", length(@rename.files))}
              </button>
              <button phx-click="close" phx-target={@myself} class="btn btn-xs btn-ghost">
                Cancel
              </button>
            </div>
          </div>

          <div
            :if={@open == :replaygain and problem.kind == :replaygain and !@busy[:replaygain]}
            class="mt-1.5 flex items-center gap-2 pb-1 pl-6 text-xs"
          >
            <span class="text-subtle">Write the measured ReplayGain to this Release's files?</span>
            <button
              id={"#{@id}-replaygain-go"}
              phx-click="write-replaygain"
              phx-target={@myself}
              class="btn btn-xs btn-primary"
            >
              Write ReplayGain
            </button>
            <button phx-click="close" phx-target={@myself} class="btn btn-xs btn-ghost">
              Cancel
            </button>
          </div>

          <div
            :if={@open == :waiting_tags and problem.kind == :waiting_tags and !@busy[:waiting_tags]}
            class="mt-1.5 flex items-center gap-2 pb-1 pl-6 text-xs"
          >
            <button
              id={"#{@id}-waiting-write"}
              phx-click="write-waiting"
              phx-target={@myself}
              class="btn btn-xs btn-primary"
            >
              Write them
            </button>
            <button
              id={"#{@id}-waiting-discard"}
              phx-click="discard-waiting"
              phx-target={@myself}
              class="btn btn-xs"
            >
              Discard them
            </button>
            <button phx-click="close" phx-target={@myself} class="btn btn-xs btn-ghost">
              Cancel
            </button>
          </div>
        </li>
      </ul>

      <p :if={@error} class="text-sm text-error">{@error}</p>
    </article>
    """
  end

  attr :kind, :atom, required: true
  attr :release, :map, required: true
  attr :myself, :any, required: true
  attr :id, :string, required: true

  # Fixed here: open its fix in the line. Not yet: where it's fixed today.
  defp problem_action(%{kind: kind} = assigns)
       when kind in [:waiting_tags, :file_names, :replaygain] do
    ~H"""
    <button
      id={@id}
      phx-click="open"
      phx-value-kind={@kind}
      phx-target={@myself}
      class="btn btn-xs btn-primary btn-soft shrink-0"
    >
      Fix
    </button>
    """
  end

  defp problem_action(assigns) do
    ~H"""
    <.link id={@id} navigate={fix_path(@kind, @release)} class="btn btn-xs btn-ghost shrink-0">
      Open
    </.link>
    """
  end

  @fix_tabs %{
    locked_changed: :metadata,
    track_tags: :metadata,
    grouping: :metadata,
    artwork: :sources,
    link_conflicts: :sources,
    unlinked: :sources,
    rips: :files
  }

  defp fix_path(kind, release), do: ~p"/releases/#{release.id}?tab=#{Map.fetch!(@fix_tabs, kind)}"

  defp busy_text(:file_names), do: "Renaming…"
  defp busy_text(:replaygain), do: "Writing ReplayGain…"
  defp busy_text(_), do: "Writing…"
end
