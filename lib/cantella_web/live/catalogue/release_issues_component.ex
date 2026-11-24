defmodule CantellaWeb.Catalogue.ReleaseIssuesComponent do
  @moduledoc """
  One Release's issues, every one fixed where it's shown: its artwork,
  title and what sets the edition apart, then each problem on its own
  line. Its own fields are fixed in place (`BulkFieldsComponent`); waiting
  tag changes, file names, ReplayGain and artwork here; rip checks,
  links, editions, "same album?", changed locks and the sources' track
  tags through `IssueFixes`. Anything written is previewed first. A fix
  running in the background shows as such, and the card looks again
  until it's done.
  """
  use CantellaWeb, :live_component

  import CantellaWeb.CatalogueComponents, only: [cover: 1, edition_line: 1]

  alias Cantella.{Issues, Naming, Renaming, Tagging}
  alias Cantella.Artwork.{Fix, Search}
  alias CantellaWeb.Catalogue.IssueFixes

  # How long a fix is shown as running before the card stops looking.
  @max_looks 60

  @impl true
  def mount(socket),
    do:
      {:ok,
       assign(socket,
         open: MapSet.new(),
         rename: nil,
         pattern: "",
         advanced: false,
         rename_error: nil,
         art: nil,
         viewer: nil,
         details: %{},
         busy: %{},
         looks: 0,
         errors: %{}
       )}

  @impl true
  def update(%{look_again: true}, socket), do: {:ok, look_again(socket)}

  def update(assigns, socket) do
    socket = socket |> assign(assigns) |> assign_new(:header, fn -> true end)

    {:ok,
     assign(socket, :can_edit, Cantella.Authorization.can?(socket.assigns.scope, :edit_library))}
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

  def handle_async(:art, {:ok, {choices, pick}}, socket) do
    {:noreply,
     socket
     |> assign(:art, %{choices: choices, pick: nil, plan: nil})
     |> pick_art(pick)}
  end

  def handle_async(:art, _failed, socket),
    do: {:noreply, socket |> assign(:art, nil) |> failed(:artwork, "Couldn't look for covers.")}

  # Searches every source, then offers the pictures with the best chosen.
  defp find_art(socket) do
    id = socket.assigns.entry.release.id

    socket
    |> assign(:art, :searching)
    |> start_async(:art, fn ->
      Search.run(id)
      Cantella.Artwork.check(id)
      choices = Fix.choices(id)
      # Its own pictures, kept so the viewer shows them full size.
      for %{own: own} when is_binary(own) <- choices, do: Fix.keep(id, own)
      best = Fix.best(choices)
      {choices, best && best.sha256}
    end)
  end

  defp pick_art(socket, nil), do: socket

  defp pick_art(%{assigns: %{art: %{} = art}} = socket, sha) do
    case Fix.plan(socket.assigns.scope, socket.assigns.entry.release.id, sha) do
      {:ok, plan} ->
        assign(socket, :art, %{art | pick: sha, plan: plan})

      _ ->
        socket
        |> assign(:art, %{art | pick: sha, plan: nil})
        |> failed(:artwork, "That cover can't be used.")
    end
  end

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
      open: MapSet.delete(socket.assigns.open, kind),
      errors: Map.delete(socket.assigns.errors, kind)
    )
  end

  # What renaming would do with the pattern typed; blank previews the usual
  # pattern, even when the Release has a saved one.
  defp plan_rename(socket) do
    %{scope: scope, entry: %{release: release}, pattern: pattern} = socket.assigns
    release = if String.trim(pattern) == "", do: %{release | naming_pattern: nil}, else: release

    case Renaming.plan(scope, release, pattern: pattern) do
      {:ok, plan} ->
        assign(socket, rename: plan, rename_error: nil)

      {:error, message} when is_binary(message) ->
        assign(socket, rename: nil, rename_error: message)

      {:error, _} ->
        socket |> assign(rename: nil) |> failed(:file_names, "Its files can't be renamed now.")
    end
  end

  defp failed(socket, kind, text),
    do: assign(socket, :errors, Map.put(socket.assigns.errors, kind, text))

  @impl true
  # Each line opens and closes on its own; opening file names plans the
  # rename, so its moves show straight away.
  def handle_event("toggle", %{"kind" => kind}, socket) do
    kind = Enum.find(Keyword.keys(Issues.kinds()), &(to_string(&1) == kind))
    open = socket.assigns.open

    cond do
      is_nil(kind) ->
        {:noreply, socket}

      MapSet.member?(open, kind) ->
        {:noreply, assign(socket, open: MapSet.delete(open, kind))}

      kind == :artwork and socket.assigns.can_edit ->
        {:noreply, socket |> assign(open: MapSet.put(open, kind)) |> find_art()}

      kind in IssueFixes.kinds() and socket.assigns.can_edit ->
        %{scope: scope, entry: %{release: release}} = socket.assigns
        detail = IssueFixes.load(kind, scope, release)

        {:noreply,
         assign(socket,
           open: MapSet.put(open, kind),
           details: Map.put(socket.assigns.details, kind, detail)
         )}

      kind == :file_names and socket.assigns.can_edit ->
        pattern = socket.assigns.entry.release.naming_pattern || ""

        {:noreply,
         socket
         |> assign(open: MapSet.put(open, kind), pattern: pattern, advanced: false)
         |> plan_rename()}

      true ->
        {:noreply, assign(socket, open: MapSet.put(open, kind))}
    end
  end

  # A button in one of IssueFixes' lines.
  def handle_event("fix", %{"act" => act} = params, socket) do
    %{scope: scope, entry: %{release: release}, details: details} = socket.assigns
    kind = IssueFixes.kind_of(act)

    case IssueFixes.act(act, params, scope, release, details[kind]) do
      {:started, kind} ->
        {:noreply, socket |> assign(:details, Map.delete(details, kind)) |> started(kind)}

      {:detail, kind, detail} ->
        {:noreply,
         socket
         |> assign(:details, Map.put(details, kind, detail))
         |> assign(:errors, Map.delete(socket.assigns.errors, kind))}

      {:error, kind, text} ->
        {:noreply, failed(socket, kind || :unknown, text)}
    end
  end

  def handle_event("write-waiting", _params, socket) do
    ids = waiting_ids(socket.assigns.entry.release.id)

    case Tagging.write_unwritten(socket.assigns.scope, ids) do
      {:ok, _} -> {:noreply, started(socket, :waiting_tags)}
      _ -> {:noreply, failed(socket, :waiting_tags, "They couldn't be written.")}
    end
  end

  def handle_event("discard-waiting", _params, socket) do
    ids = waiting_ids(socket.assigns.entry.release.id, :all)

    case Tagging.discard(socket.assigns.scope, ids) do
      {:ok, _} -> {:noreply, started(socket, :waiting_tags)}
      _ -> {:noreply, failed(socket, :waiting_tags, "They couldn't be discarded.")}
    end
  end

  def handle_event("toggle-advanced", _params, socket),
    do: {:noreply, assign(socket, :advanced, !socket.assigns.advanced)}

  # The pattern being typed: previewed as it goes, saved only when asked.
  def handle_event("rename-pattern", %{"pattern" => pattern}, socket),
    do: {:noreply, socket |> assign(:pattern, pattern) |> plan_rename()}

  # Fills the box with the usual pattern, to edit from there.
  def handle_event("start-pattern", _params, socket),
    do: {:noreply, socket |> assign(:pattern, Naming.library_pattern()) |> plan_rename()}

  def handle_event("save-pattern", _params, socket) do
    %{scope: scope, entry: %{release: release}, pattern: pattern} = socket.assigns

    case Naming.put_release_pattern(scope, release, pattern) do
      {:ok, release} ->
        {:noreply,
         socket
         |> assign(:entry, %{socket.assigns.entry | release: release})
         |> assign(:pattern, release.naming_pattern || "")
         |> plan_rename()
         |> look_again()}

      {:error, _} ->
        {:noreply, failed(socket, :file_names, "That pattern can't be saved. Fix it first.")}
    end
  end

  def handle_event("clear-pattern", _params, socket) do
    %{scope: scope, entry: %{release: release}} = socket.assigns
    {:ok, release} = Naming.put_release_pattern(scope, release, "")

    {:noreply,
     socket
     |> assign(:entry, %{socket.assigns.entry | release: release})
     |> assign(:pattern, "")
     |> plan_rename()
     |> look_again()}
  end

  def handle_event("rename", _params, socket) do
    %{scope: scope, entry: %{release: release}, rename: plan} = socket.assigns

    case plan && Renaming.create(scope, release, plan) do
      {:ok, _} -> {:noreply, started(socket, :file_names)}
      _ -> {:noreply, failed(socket, :file_names, "They couldn't be renamed.")}
    end
  end

  def handle_event("art-pick", %{"sha" => sha}, socket),
    do:
      {:noreply,
       socket |> assign(:errors, Map.delete(socket.assigns.errors, :artwork)) |> pick_art(sha)}

  # The viewer: one cover large, beside the current one, or swiped over
  # it; stepping through every cover found.
  def handle_event("art-view", %{"sha" => sha}, %{assigns: %{art: %{choices: choices}}} = socket) do
    index = Enum.find_index(choices, &(&1.sha256 == sha)) || 0
    mode = (socket.assigns.viewer && socket.assigns.viewer.mode) || "single"
    {:noreply, assign(socket, :viewer, %{index: index, mode: mode})}
  end

  def handle_event(
        "art-step",
        %{"by" => by},
        %{assigns: %{viewer: %{} = viewer, art: art}} = socket
      ) do
    count = length(art.choices)
    by = if is_binary(by), do: String.to_integer(by), else: by
    {:noreply, assign(socket, :viewer, %{viewer | index: Integer.mod(viewer.index + by, count)})}
  end

  def handle_event("art-mode", %{"mode" => mode}, %{assigns: %{viewer: %{} = viewer}} = socket)
      when mode in ["single", "side", "swipe"],
      do: {:noreply, assign(socket, :viewer, %{viewer | mode: mode})}

  def handle_event("art-close", _params, socket), do: {:noreply, assign(socket, :viewer, nil)}

  def handle_event(event, _params, socket) when event in ["art-step", "art-mode"],
    do: {:noreply, socket}

  def handle_event("art-write", _params, %{assigns: %{art: %{pick: pick}}} = socket)
      when is_binary(pick) do
    case Fix.apply(socket.assigns.scope, socket.assigns.entry.release.id, pick) do
      {:ok, _change} ->
        {:noreply, socket |> assign(:art, nil) |> started(:artwork)}

      {:error, :nothing_to_do} ->
        {:noreply, failed(socket, :artwork, "Every folder and file already has this cover.")}

      _ ->
        {:noreply, failed(socket, :artwork, "It couldn't be written.")}
    end
  end

  def handle_event("write-replaygain", _params, socket) do
    case Cantella.ReplayGain.write(socket.assigns.scope, [socket.assigns.entry.release.id]) do
      :ok -> {:noreply, started(socket, :replaygain)}
      _ -> {:noreply, failed(socket, :replaygain, "It couldn't be written.")}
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
          data-open={to_string(MapSet.member?(@open, problem.kind))}
          class="px-2 py-1.5"
        >
          <div class="flex min-h-8 items-center gap-2">
            <button
              :if={!@busy[problem.kind]}
              id={"#{@id}-#{problem.kind}-toggle"}
              type="button"
              phx-click="toggle"
              phx-value-kind={problem.kind}
              phx-target={@myself}
              aria-expanded={to_string(MapSet.member?(@open, problem.kind))}
              aria-controls={"#{@id}-#{problem.kind}-body"}
              title={if MapSet.member?(@open, problem.kind), do: "Close", else: "Open"}
              class="btn btn-ghost btn-xs btn-square shrink-0 text-faint hover:bg-transparent hover:text-base-content"
            >
              <.icon
                name="hero-chevron-right-mini"
                class={[
                  "size-4 transition-transform duration-150",
                  MapSet.member?(@open, problem.kind) && "rotate-90"
                ]}
              />
            </button>
            <.icon
              :if={@busy[problem.kind]}
              name="hero-arrow-path"
              class="size-4 shrink-0 text-primary motion-safe:animate-spin"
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
          </div>

          <div
            :if={MapSet.member?(@open, problem.kind) and !@busy[problem.kind]}
            id={"#{@id}-#{problem.kind}-body"}
            class="mt-1.5 space-y-2 pb-1 pl-8 text-xs"
          >
            <.problem_body
              kind={problem.kind}
              id={@id}
              release={@release}
              rename={@rename}
              pattern={@pattern}
              advanced={@advanced}
              rename_error={@rename_error}
              art={@art}
              detail={@details[problem.kind]}
              can_edit={@can_edit}
              myself={@myself}
            />
            <p :if={@errors[problem.kind]} class="text-error">{@errors[problem.kind]}</p>
          </div>
        </li>
      </ul>

      <.art_viewer
        :if={@viewer != nil and is_map(@art) and @art.choices != []}
        id={"#{@id}-viewer"}
        art={@art}
        viewer={@viewer}
        release={@release}
        myself={@myself}
      />
    </article>
    """
  end

  attr :id, :string, required: true
  attr :art, :map, required: true
  attr :viewer, :map, required: true
  attr :release, :map, required: true
  attr :myself, :any, required: true

  # Full screen: the cover as large as it'll go, beside the current one,
  # or swiped over it; arrows (and ←/→) step through every cover found,
  # 1/2/3 switch views, Esc closes.
  defp art_viewer(assigns) do
    choices = assigns.art.choices
    shown = Enum.at(choices, assigns.viewer.index)
    # What the Release has now: its own copy, not a bigger one found elsewhere.
    current =
      case Enum.find(choices, & &1.own) do
        nil -> nil
        c -> %{sha256: c.own, size: if(c.own == c.sha256, do: "#{c.width}×#{c.height}")}
      end

    assigns = assign(assigns, shown: shown, current: current, count: length(choices))

    ~H"""
    <div
      id={@id}
      role="dialog"
      aria-modal="true"
      aria-label={"Covers for #{@release.title}"}
      phx-hook=".ArtViewer"
      phx-target={@myself}
      data-mode={@viewer.mode}
      tabindex="-1"
      class="fixed inset-0 z-50 flex flex-col bg-black/90 text-white outline-none"
    >
      <header class="flex flex-wrap items-center gap-3 px-4 py-3">
        <div class="min-w-0 flex-1">
          <p class="truncate font-medium">{@release.title}</p>
          <p class="truncate text-sm text-white/70" id={"#{@id}-caption"}>
            {@viewer.index + 1} of {@count} · {@shown.width}×{@shown.height} · {if @shown.own,
              do: "Yours",
              else: hd(@shown.where)} · {tier_text(@shown.tier)}
          </p>
        </div>

        <div class="join" role="tablist">
          <button
            :for={
              {mode, label, key} <- [
                {"single", "Single", "1"},
                {"side", "Side by side", "2"},
                {"swipe", "Swipe", "3"}
              ]
            }
            id={"#{@id}-mode-#{mode}"}
            role="tab"
            aria-selected={to_string(@viewer.mode == mode)}
            phx-click="art-mode"
            phx-value-mode={mode}
            phx-target={@myself}
            title={"#{label} (#{key})"}
            class={[
              "btn btn-sm join-item",
              if(@viewer.mode == mode, do: "btn-primary", else: "btn-ghost text-white")
            ]}
          >
            {label}
          </button>
        </div>

        <button
          :if={@art.pick != @shown.sha256}
          id={"#{@id}-use"}
          phx-click="art-pick"
          phx-value-sha={@shown.sha256}
          phx-target={@myself}
          class="btn btn-sm btn-primary"
        >
          Use this
        </button>
        <span :if={@art.pick == @shown.sha256} class="badge badge-primary">Chosen</span>

        <button
          id={"#{@id}-close"}
          phx-click="art-close"
          phx-target={@myself}
          title="Close (Esc)"
          class="btn btn-sm btn-ghost btn-square text-white"
        >
          <.icon name="hero-x-mark" class="size-5" />
        </button>
      </header>

      <div class="relative flex min-h-0 flex-1 items-center justify-center gap-4 px-14 pb-2">
        <button
          :if={@count > 1}
          id={"#{@id}-prev"}
          phx-click="art-step"
          phx-value-by="-1"
          phx-target={@myself}
          title="Previous (←)"
          class="btn btn-circle btn-ghost absolute left-2 top-1/2 -translate-y-1/2 text-white"
        >
          <.icon name="hero-chevron-left" class="size-7" />
        </button>

        <img
          :if={@viewer.mode == "single"}
          id={"#{@id}-image"}
          src={~p"/artwork/original/#{@shown.sha256}"}
          alt=""
          class="max-h-full max-w-full object-contain"
        />

        <div :if={@viewer.mode == "side"} class="grid h-full w-full grid-cols-2 gap-4">
          <figure class="flex min-h-0 flex-col items-center justify-center gap-2">
            <img
              :if={@current}
              src={~p"/artwork/original/#{@current.sha256}"}
              alt=""
              class="min-h-0 max-w-full flex-1 object-contain"
            />
            <p :if={!@current} class="flex flex-1 items-center text-white/60">No cover yet</p>
            <figcaption class="text-sm text-white/70">
              Now{if @current && @current.size, do: " · #{@current.size}"}
            </figcaption>
          </figure>
          <figure class="flex min-h-0 flex-col items-center justify-center gap-2">
            <img
              src={~p"/artwork/original/#{@shown.sha256}"}
              alt=""
              class="min-h-0 max-w-full flex-1 object-contain"
            />
            <figcaption class="text-sm text-white/70">
              {if @shown.own, do: "Yours", else: "New"} · {@shown.width}×{@shown.height}
            </figcaption>
          </figure>
        </div>

        <div
          :if={@viewer.mode == "swipe"}
          id={"#{@id}-swipe"}
          data-swipe
          class="relative aspect-square h-full max-h-full max-w-full cursor-ew-resize touch-none select-none"
          style="--split: 50%"
        >
          <img
            :if={@current}
            src={~p"/artwork/original/#{@current.sha256}"}
            alt=""
            draggable="false"
            class="absolute inset-0 h-full w-full object-contain"
          />
          <div
            :if={!@current}
            class="absolute inset-0 grid place-items-center bg-white/5 text-white/60"
          >
            No cover yet
          </div>
          <img
            src={~p"/artwork/original/#{@shown.sha256}"}
            alt=""
            draggable="false"
            class="absolute inset-0 h-full w-full object-contain"
            style="clip-path: inset(0 0 0 var(--split))"
          />
          <div
            class="pointer-events-none absolute inset-y-0 w-0.5 bg-white shadow-[0_0_8px_rgba(0,0,0,0.8)]"
            style="left: var(--split)"
          >
            <span class="absolute top-1/2 left-1/2 grid size-9 -translate-x-1/2 -translate-y-1/2 place-items-center rounded-full bg-white text-black shadow-lg">
              <.icon name="hero-arrows-right-left-mini" class="size-5" />
            </span>
          </div>
          <span class="absolute top-2 left-2 rounded bg-black/60 px-2 py-0.5 text-xs">Now</span>
          <span class="absolute top-2 right-2 rounded bg-black/60 px-2 py-0.5 text-xs">New</span>
          <input
            type="range"
            min="0"
            max="100"
            value="50"
            aria-label="Show more of the new cover or the current one"
            class="sr-only"
            data-swipe-range
          />
        </div>

        <button
          :if={@count > 1}
          id={"#{@id}-next"}
          phx-click="art-step"
          phx-value-by="1"
          phx-target={@myself}
          title="Next (→)"
          class="btn btn-circle btn-ghost absolute right-2 top-1/2 -translate-y-1/2 text-white"
        >
          <.icon name="hero-chevron-right" class="size-7" />
        </button>
      </div>

      <nav class="flex justify-center gap-2 overflow-x-auto px-4 pb-4 pt-2" aria-label="Every cover">
        <button
          :for={{choice, i} <- Enum.with_index(@art.choices)}
          phx-click="art-view"
          phx-value-sha={choice.sha256}
          phx-target={@myself}
          title={"#{choice.width}×#{choice.height} · #{tier_text(choice.tier)}"}
          class={[
            "relative size-16 shrink-0 overflow-hidden rounded border-2 transition",
            if(i == @viewer.index,
              do: "border-white",
              else: "border-transparent opacity-60 hover:opacity-100"
            )
          ]}
        >
          <img src={~p"/artwork/#{choice.sha256}"} alt="" class="size-full object-cover" />
          <span
            :if={@art.pick == choice.sha256}
            class="absolute right-0.5 bottom-0.5 size-2.5 rounded-full bg-primary ring-2 ring-black"
          />
        </button>
      </nav>
    </div>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".ArtViewer">
      export default {
        mounted() {
          this.el.focus()
          document.body.classList.add("overflow-hidden")
          this.onKey = (e) => {
            const send = (event, payload) => this.pushEventTo(this.el, event, payload)
            if (e.key === "ArrowLeft") { e.preventDefault(); send("art-step", {by: -1}) }
            else if (e.key === "ArrowRight") { e.preventDefault(); send("art-step", {by: 1}) }
            else if (e.key === "Escape") { e.preventDefault(); send("art-close", {}) }
            else if (e.key === "1") send("art-mode", {mode: "single"})
            else if (e.key === "2") send("art-mode", {mode: "side"})
            else if (e.key === "3") send("art-mode", {mode: "swipe"})
          }
          window.addEventListener("keydown", this.onKey)
          this.bindSwipe()
        },
        updated() { this.bindSwipe() },
        destroyed() {
          window.removeEventListener("keydown", this.onKey)
          document.body.classList.remove("overflow-hidden")
        },
        // Drag (or arrow-key the hidden range) to move the divide; where it
        // sits is kept as covers change, without asking the server.
        bindSwipe() {
          const box = this.el.querySelector("[data-swipe]")
          if (!box || box.dataset.bound) { if (box && this.split) box.style.setProperty("--split", this.split); return }
          box.dataset.bound = "1"
          if (this.split) box.style.setProperty("--split", this.split)
          const range = box.querySelector("[data-swipe-range]")
          const set = (pct) => {
            pct = Math.max(0, Math.min(100, pct))
            this.split = pct + "%"
            box.style.setProperty("--split", this.split)
            if (range) range.value = pct
          }
          const at = (e) => {
            const r = box.getBoundingClientRect()
            set(((e.clientX - r.left) / r.width) * 100)
          }
          box.addEventListener("pointerdown", (e) => { box.setPointerCapture(e.pointerId); at(e) })
          box.addEventListener("pointermove", (e) => { if (box.hasPointerCapture(e.pointerId)) at(e) })
          if (range) range.addEventListener("input", () => set(Number(range.value)))
        }
      }
    </script>
    """
  end

  attr :id, :string, required: true
  attr :release, :map, required: true

  # A plain-language guide to the pattern, with what each variable gives
  # for this Release's first track.
  defp naming_help(assigns) do
    assigns = assign(assigns, :rows, help_rows(assigns.release))

    ~H"""
    <div id={@id} class="space-y-2 rounded-box border border-base-300 p-3">
      <p class="text-subtle">
        A pattern is the file's path, built from the album's details. Write a detail between
        <code>%</code>
        signs, for example <code>%album%</code>, and Cantella swaps in this
        Release's value.
      </p>
      <ul class="list-disc space-y-0.5 pl-5 text-muted">
        <li>
          A <code>/</code>
          starts a new folder. What comes after the last <code>/</code>
          is the file name, and the extension (<code>.flac</code>) is added for you.
        </li>
        <li>
          Anything else you type stays as written, such as <code> (Custom Remaster)</code>.
        </li>
        <li>
          <code>$num(%tracknumber%,2)</code> pads the track number to two digits: 01, 02…
        </li>
      </ul>
      <table :if={@rows != []} class="w-full">
        <thead>
          <tr class="text-left text-muted">
            <th class="pb-1 font-normal">Write</th>
            <th class="pb-1 font-normal">It means</th>
            <th class="pb-1 font-normal">On this Release</th>
          </tr>
        </thead>
        <tbody class="divide-y divide-base-200">
          <tr :for={{name, meaning, example} <- @rows}>
            <td class="py-0.5 pr-3 font-mono">%{name}%</td>
            <td class="py-0.5 pr-3 text-subtle">{meaning}</td>
            <td class="py-0.5 font-mono">{example}</td>
          </tr>
        </tbody>
      </table>
      <p class="text-muted">
        This is MusicBrainz Picard's naming script, so Picard's guides apply:
        <.link
          href="https://picard-docs.musicbrainz.org/en/latest/tutorials/naming_script.html"
          target="_blank"
          rel="noopener noreferrer"
          class="link"
        >
          writing a file naming script
        </.link>
        and <.link
          href="https://picard-docs.musicbrainz.org/en/latest/variables/variables.html"
          target="_blank"
          rel="noopener noreferrer"
          class="link"
        >
          every tag and variable
        </.link>.
      </p>
    </div>
    """
  end

  @help_variables [
    {"albumartist", "The album's artist"},
    {"album", "The album's title"},
    {"date", "Release date"},
    {"originalyear", "Year first released"},
    {"tracknumber", "Track number"},
    {"title", "Track title"},
    {"artist", "The track's artist"},
    {"discnumber", "Disc number"},
    {"label", "Record label"},
    {"catalognumber", "Catalogue number"}
  ]

  # `{name, meaning, example}` for the variables worth knowing, using the
  # Release's first file; variables it has no value for are left out.
  defp help_rows(release) do
    with %{} = track <- Enum.find(release.tracks, &(&1.audio_files != [])),
         [file | _] <- track.audio_files do
      vars = Cantella.Naming.variables(release, track, file)

      for {name, meaning} <- @help_variables, value = vars[name], value not in [nil, ""] do
        {name, meaning, value}
      end
    else
      _ -> []
    end
  end

  attr :kind, :atom, required: true
  attr :id, :string, required: true
  attr :release, :map, required: true
  attr :rename, :map, default: nil
  attr :pattern, :string, default: ""
  attr :advanced, :boolean, default: false
  attr :rename_error, :string, default: nil
  attr :art, :any, default: nil
  attr :detail, :any, default: nil
  attr :can_edit, :boolean, required: true
  attr :myself, :any, required: true

  # What an open line holds: its fix, or where it's fixed today.
  defp problem_body(%{kind: :file_names, can_edit: true} = assigns) do
    assigns =
      assign(assigns,
        saved: assigns.release.naming_pattern,
        library: Naming.library_pattern()
      )

    ~H"""
    <div :if={@rename} id={"#{@id}-rename-preview"} class="space-y-1">
      <p class="text-subtle">
        {ngettext("1 file moves", "%{count} files move", length(@rename.files))}
        <span :if={@rename.skipped != []} class="text-warning">
          · {length(@rename.skipped)} stay where they are
        </span>
      </p>
      <ul class="max-h-48 space-y-0.5 overflow-y-auto font-mono">
        <li :for={entry <- @rename.files}>
          <span class="text-muted">{entry.from}</span> → {entry.to}
        </li>
        <li :for={entry <- @rename.skipped} class="text-warning">
          {entry.from} · <span class="font-sans">{entry.reason}</span>
        </li>
      </ul>
    </div>
    <button
      :if={@rename && @rename.files != []}
      id={"#{@id}-rename-go"}
      phx-click="rename"
      phx-target={@myself}
      class="btn btn-xs btn-primary"
    >
      {ngettext("Rename 1 file", "Rename %{count} files", length(@rename.files))}
    </button>
    <button
      id={"#{@id}-advanced-toggle"}
      phx-click="toggle-advanced"
      phx-target={@myself}
      aria-expanded={to_string(@advanced)}
      class="flex items-center gap-1 text-muted hover:text-base-content"
    >
      <.icon
        name={if @advanced, do: "hero-chevron-down-mini", else: "hero-chevron-right-mini"}
        class="size-4"
      /> Advanced: naming pattern
      <span :if={@saved} class="badge badge-xs badge-soft badge-primary">saved</span>
    </button>
    <div :if={@advanced} id={"#{@id}-advanced"} class="space-y-1">
      <form
        id={"#{@id}-rename-form"}
        phx-change="rename-pattern"
        phx-target={@myself}
        class="space-y-1"
      >
        <label for={"#{@id}-rename-pattern"} class="text-subtle">
          Naming pattern for this Release
        </label>
        <textarea
          name="pattern"
          id={"#{@id}-rename-pattern"}
          rows="2"
          spellcheck="false"
          phx-debounce="300"
          placeholder="Empty: this Release uses the usual pattern"
          class="textarea textarea-sm w-full font-mono text-xs"
        >{@pattern}</textarea>
        <p :if={@rename_error} id={"#{@id}-rename-error"} class="text-error">
          <.icon name="hero-exclamation-circle" class="size-4" /> {@rename_error}
        </p>
      </form>
      <div class="flex flex-wrap gap-2">
        <button
          :if={@pattern == ""}
          id={"#{@id}-start-pattern"}
          phx-click="start-pattern"
          phx-target={@myself}
          class="btn btn-xs btn-ghost"
        >
          Start from the usual pattern
        </button>
        <button
          :if={@pattern != (@saved || "") and !@rename_error}
          id={"#{@id}-save-pattern"}
          phx-click="save-pattern"
          phx-target={@myself}
          class="btn btn-xs"
        >
          Save for this Release
        </button>
        <button
          :if={@saved}
          id={"#{@id}-clear-pattern"}
          phx-click="clear-pattern"
          phx-target={@myself}
          class="btn btn-xs btn-ghost"
        >
          Use the usual pattern
        </button>
      </div>
      <.naming_help id={"#{@id}-naming-help"} release={@release} />
    </div>
    <p :if={@pattern != (@saved || "") and @pattern != ""} class="text-muted">
      Not saved yet: after renaming, this Release will show as needing a rename again.
    </p>
    """
  end

  defp problem_body(%{kind: :replaygain, can_edit: true} = assigns) do
    ~H"""
    <div class="flex items-center gap-2">
      <span class="text-subtle">Write the measured ReplayGain to this Release's files.</span>
      <button
        id={"#{@id}-replaygain-go"}
        phx-click="write-replaygain"
        phx-target={@myself}
        class="btn btn-xs btn-primary"
      >
        Write ReplayGain
      </button>
    </div>
    """
  end

  defp problem_body(%{kind: :waiting_tags, can_edit: true} = assigns) do
    ~H"""
    <div class="flex items-center gap-2">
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
    </div>
    """
  end

  defp problem_body(%{kind: :artwork, can_edit: true} = assigns) do
    ~H"""
    <p :if={@art == :searching} id={"#{@id}-art-searching"} class="text-muted">
      <.icon name="hero-arrow-path" class="size-3.5 motion-safe:animate-spin" />
      Looking for covers on MusicBrainz, Discogs, Apple Music and Deezer…
    </p>

    <div :if={is_map(@art)} id={"#{@id}-art"} class="space-y-2">
      <p :if={@art.choices == []} class="text-muted">No covers found anywhere.</p>

      <div class="flex flex-wrap gap-2">
        <div
          :for={choice <- @art.choices}
          id={"#{@id}-art-#{choice.sha256}"}
          data-tier={choice.tier}
          data-picked={to_string(@art.pick == choice.sha256)}
          class={[
            "w-40 space-y-0.5 rounded-box border p-1.5",
            if(@art.pick == choice.sha256, do: "border-primary bg-primary/5", else: "border-base-300")
          ]}
        >
          <button
            type="button"
            phx-click="art-view"
            phx-value-sha={choice.sha256}
            phx-target={@myself}
            title="View large and compare"
            class="block w-full cursor-zoom-in"
          >
            <img
              src={~p"/artwork/#{choice.sha256}"}
              alt=""
              loading="lazy"
              class="aspect-square w-full rounded object-cover"
            />
          </button>
          <p class="truncate font-medium">{choice.width}×{choice.height}</p>
          <p class="truncate text-muted" title={Enum.join(choice.where, ", ")}>
            {if choice.own, do: "Yours", else: hd(choice.where)}
          </p>
          <p class={["truncate", tier_class(choice.tier)]}>{tier_text(choice.tier)}</p>
          <button
            :if={@art.pick != choice.sha256}
            type="button"
            phx-click="art-pick"
            phx-value-sha={choice.sha256}
            phx-target={@myself}
            class="btn btn-ghost btn-xs w-full"
          >
            Use this
          </button>
          <p :if={@art.pick == choice.sha256} class="text-center font-medium text-primary">Chosen</p>
        </div>
      </div>

      <div :if={@art.plan} class="flex flex-wrap items-center gap-x-3 gap-y-1">
        <button
          id={"#{@id}-art-write"}
          phx-click="art-write"
          phx-target={@myself}
          disabled={@art.plan.folder == [] and @art.plan.files == []}
          class="btn btn-xs btn-primary"
        >
          Write cover
        </button>
        <span class="text-subtle">{art_summary(@art.plan)}</span>
      </div>
    </div>
    """
  end

  defp problem_body(%{kind: kind, can_edit: true, detail: detail} = assigns)
       when detail != nil do
    if kind in IssueFixes.kinds() do
      ~H"""
      <IssueFixes.body kind={@kind} detail={@detail} id={@id} release={@release} myself={@myself} />
      """
    else
      ~H""
    end
  end

  defp problem_body(%{kind: kind, can_edit: false} = assigns)
       when kind in [
              :file_names,
              :replaygain,
              :waiting_tags,
              :artwork,
              :rips,
              :link_conflicts,
              :unlinked,
              :grouping,
              :locked_changed,
              :track_tags
            ] do
    ~H"""
    <p class="text-subtle">Only Editors can fix this.</p>
    """
  end

  defp tier_text("edition"), do: "This edition"
  defp tier_text("album"), do: "The album: may not be your edition"
  defp tier_text(_store), do: "Store artwork"

  defp tier_class("edition"), do: "text-success"
  defp tier_class(_tier), do: "text-muted"

  defp art_summary(plan) do
    [
      plan.folder != [] &&
        ngettext("1 folder image", "%{count} folder images", length(plan.folder)),
      plan.files != [] &&
        ngettext("embedded in 1 file", "embedded in %{count} files", length(plan.files)),
      plan.unwritable != [] && "#{length(plan.unwritable)} can't be written now"
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> "Every folder and file already has this cover."
      parts -> Enum.join(parts, ", ")
    end
  end

  defp busy_text(:artwork), do: "Writing the cover…"
  defp busy_text(:file_names), do: "Renaming…"
  defp busy_text(:replaygain), do: "Writing ReplayGain…"
  defp busy_text(_), do: "Writing…"
end
