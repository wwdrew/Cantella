defmodule CantellaWeb.Catalogue.CoverComponent do
  @moduledoc """
  A Release's cover, chosen in place on its page (#169, #64): every
  picture it could use in one gallery, grouped by where it lives (your
  files, your folder, your edition, found online), and the folder and the
  files picked apart. Nothing is written until the preview is approved, and
  every Artwork Change can be undone. Tells its page when it's done with
  `{:cover_closed, :written | :cancelled, message}`.
  """
  use CantellaWeb, :live_component

  import CantellaWeb.TaggingComponents, only: [tag_preview: 1]

  alias Cantella.Artwork
  alias Cantella.Artwork.{Fix, Search}
  alias Cantella.Catalogue

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    if socket.assigns[:loaded] == assigns.release_id do
      {:ok, socket}
    else
      {:ok, socket |> load(assigns.release_id) |> search(assigns[:search])}
    end
  end

  defp load(socket, release_id) do
    choices = Fix.choices(release_id)
    # Its own pictures, kept so the viewer shows them full size.
    for %{own: own} when is_binary(own) <- choices, do: Fix.keep(release_id, own)

    assign(socket,
      loaded: release_id,
      title: title(socket.assigns.scope, release_id),
      choices: choices,
      min_size: Artwork.min_size(),
      picks: %{embed: nil, folder: nil},
      plan: nil,
      viewer: nil,
      searching: false
    )
  end

  # What the search found joins the choices. The Editor may have picked or
  # previewed while it ran: that stays.
  defp offer(socket, release_id) do
    %{choices: before, viewer: viewer} = socket.assigns
    choices = Fix.choices(release_id)
    for %{own: own} when is_binary(own) <- choices, do: Fix.keep(release_id, own)

    viewer =
      with %{index: index} <- viewer,
           %{sha256: sha} <- Enum.at(before, index) do
        %{viewer | index: Enum.find_index(choices, &(sha in &1.members)) || 0}
      end

    assign(socket, choices: choices, viewer: viewer)
  end

  defp title(scope, release_id) do
    case Catalogue.get_release(scope, release_id) do
      {:ok, release} -> release.title
      _ -> ""
    end
  end

  # Asks every source for covers, then offers what it found with the rest.
  defp search(socket, true) do
    id = socket.assigns.release_id

    socket
    |> assign(:searching, true)
    |> start_async(:search, fn ->
      Search.run(id)
      Artwork.check(id)
      id
    end)
  end

  defp search(socket, _), do: socket

  @impl true
  def handle_async(:search, {:ok, id}, socket) do
    {:noreply, socket |> offer(id) |> assign(:searching, false)}
  end

  def handle_async(:search, _failed, socket), do: {:noreply, assign(socket, :searching, false)}

  @impl true
  def handle_event("pick", %{"for" => target, "sha" => sha}, socket) do
    picks =
      case target do
        "both" -> %{embed: sha, folder: sha}
        "embed" -> %{socket.assigns.picks | embed: toggle(socket.assigns.picks.embed, sha)}
        "folder" -> %{socket.assigns.picks | folder: toggle(socket.assigns.picks.folder, sha)}
      end

    {:noreply, assign(socket, picks: picks, plan: nil)}
  end

  def handle_event("best", _params, socket) do
    case Fix.best(socket.assigns.choices) do
      nil ->
        {:noreply, socket}

      best ->
        {:noreply, assign(socket, picks: %{embed: best.sha256, folder: best.sha256}, plan: nil)}
    end
  end

  # The viewer: one cover large, beside the current one, or swiped over
  # it; stepping through every cover found.
  def handle_event("view", %{"sha" => sha}, socket) do
    index = Enum.find_index(socket.assigns.choices, &(&1.sha256 == sha)) || 0
    mode = (socket.assigns.viewer && socket.assigns.viewer.mode) || "single"
    {:noreply, assign(socket, :viewer, %{index: index, mode: mode})}
  end

  def handle_event("view-step", %{"by" => by}, %{assigns: %{viewer: %{} = viewer}} = socket) do
    by = CantellaWeb.Params.int(by) || 0
    count = length(socket.assigns.choices)
    {:noreply, assign(socket, :viewer, %{viewer | index: Integer.mod(viewer.index + by, count)})}
  end

  def handle_event("view-mode", %{"mode" => mode}, %{assigns: %{viewer: %{} = viewer}} = socket)
      when mode in ["single", "side", "swipe"],
      do: {:noreply, assign(socket, :viewer, %{viewer | mode: mode})}

  def handle_event("view-close", _params, socket), do: {:noreply, assign(socket, :viewer, nil)}

  def handle_event(event, _params, socket) when event in ["view-step", "view-mode"],
    do: {:noreply, socket}

  def handle_event("clear", _params, socket),
    do: {:noreply, assign(socket, picks: %{embed: nil, folder: nil}, plan: nil)}

  def handle_event("preview", _params, socket) do
    %{scope: scope, release_id: id, picks: picks} = socket.assigns
    {:ok, plan} = Fix.plan_picks(scope, id, picks)
    {:noreply, assign(socket, :plan, plan)}
  end

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, :plan, nil)}

  def handle_event("cancel", _params, socket) do
    done(socket, :cancelled, nil)
    {:noreply, socket}
  end

  def handle_event("write", _params, socket) do
    %{scope: scope, release_id: id, picks: picks} = socket.assigns

    case Fix.apply_picks(scope, id, picks) do
      {:ok, _change} ->
        done(socket, :written, "Writing the cover. You can undo it from Tag history.")

      {:error, _} ->
        send(self(), {:cover_flash, :error, "That couldn't be done. Look at the preview again."})
    end

    {:noreply, socket}
  end

  # Tells whoever opened it: a component by `notify`, else its page.
  defp done(socket, how, message) do
    case socket.assigns[:notify] do
      {module, id} -> send_update(module, id: id, cover_closed: {how, message})
      nil -> send(self(), {:cover_closed, how, message})
    end
  end

  defp picked(picks), do: Enum.reject(Map.values(picks), &is_nil/1)

  defp tier_text("edition"), do: "This edition"
  defp tier_text("album"), do: "The album: may not be your edition"
  defp tier_text(_store), do: "Store artwork"

  defp toggle(current, sha), do: if(current == sha, do: nil, else: sha)

  defp sections(choices) do
    [
      {"In your files and folder", Enum.filter(choices, & &1.own)},
      {"Your edition", Enum.filter(choices, &(!&1.own and &1.tier == "edition"))},
      {"The album's usual cover", Enum.filter(choices, &(!&1.own and &1.tier == "album"))},
      {"Found online", Enum.filter(choices, &(!&1.own and &1.tier == "store"))}
    ]
    |> Enum.reject(fn {_title, list} -> list == [] end)
  end

  defp small?(choice, min), do: min(choice.width || 0, choice.height || 0) < min

  defp selected(picks, choice) do
    for {target, sha} <- picks, sha in choice.members, do: target
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} class={["space-y-4", !assigns[:embedded] && "panel animate-rise"]}>
      <p :if={@searching} id={"#{@id}-searching"} class="text-muted">
        <.icon name="hero-arrow-path" class="size-3.5 motion-safe:animate-spin" />
        Looking for more covers on MusicBrainz, Discogs, Apple Music and Deezer…
      </p>
      <div :if={!assigns[:embedded]} class="flex items-center justify-between gap-2">
        <h2 class="font-semibold">Cover</h2>
        <button
          id="close-cover"
          type="button"
          phx-click="cancel"
          phx-target={@myself}
          class="btn btn-ghost btn-xs btn-square"
          aria-label="Close"
        >
          <.icon name="hero-x-mark" class="size-4" />
        </button>
      </div>

      <p :if={@choices == []} class="text-sm text-muted">
        There's no art to choose from yet.
      </p>

      <div :if={!@plan} class="space-y-5">
        <p :if={@choices != []} class="text-sm text-muted">
          Choose what goes in the files and what goes in the folder, together or apart. Anything not
          chosen is left as it is.
        </p>

        <div :for={{title, list} <- sections(@choices)} class="space-y-2">
          <h3 class="text-xs font-semibold uppercase tracking-wider text-faint">{title}</h3>
          <div class="grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-5">
            <div
              :for={choice <- list}
              id={"cover-#{choice.sha256}"}
              data-tier={choice.tier}
              data-picked={to_string(selected(@picks, choice) != [])}
              class={[
                "space-y-2 rounded-box border-2 p-2 text-xs transition-colors",
                if(selected(@picks, choice) != [],
                  do: "border-primary bg-primary/5",
                  else: "border-base-300"
                )
              ]}
            >
              <button
                type="button"
                phx-click="view"
                phx-target={@myself}
                phx-value-sha={choice.sha256}
                title="View large and compare"
                class="block w-full cursor-zoom-in"
              >
                <img
                  src={~p"/artwork/#{choice.sha256}"}
                  alt={Enum.join(choice.where, ", ")}
                  loading="lazy"
                  class="aspect-square w-full rounded bg-base-300 object-contain"
                />
              </button>
              <div class="space-y-0.5">
                <p class="font-medium tabular-nums">
                  {choice.width}×{choice.height}
                  <span :if={small?(choice, @min_size)} class="badge badge-warning badge-xs ml-1">
                    Small
                  </span>
                </p>
                <p class="truncate text-muted" title={Enum.join(choice.where, ", ")}>
                  {Enum.join(choice.where, ", ")}
                </p>
                <p class="flex flex-wrap gap-1">
                  <span :if={choice.embedded > 0} class="badge badge-ghost badge-xs">
                    In {ngettext("1 file", "%{count} files", choice.embedded)}
                  </span>
                  <span :if={choice.folder != []} class="badge badge-ghost badge-xs">
                    In folder
                  </span>
                </p>
              </div>
              <div class="flex flex-wrap gap-1">
                <button
                  :for={
                    {target, label} <- [{"embed", "Files"}, {"folder", "Folder"}, {"both", "Both"}]
                  }
                  id={"pick-#{target}-#{choice.sha256}"}
                  type="button"
                  phx-click="pick"
                  phx-target={@myself}
                  phx-value-for={target}
                  phx-value-sha={choice.sha256}
                  class={[
                    "btn btn-xs",
                    target in Enum.map(selected(@picks, choice), &to_string/1) && "btn-primary"
                  ]}
                >
                  {label}
                </button>
              </div>
            </div>
          </div>
        </div>

        <div class="flex items-center justify-end gap-2">
          <button
            :if={@choices != []}
            id="best-cover"
            type="button"
            phx-click="best"
            phx-target={@myself}
            class="btn btn-ghost btn-sm"
          >
            Use the best for both
          </button>
          <button
            :if={@picks.embed || @picks.folder}
            id="clear-cover"
            type="button"
            phx-click="clear"
            phx-target={@myself}
            class="btn btn-ghost btn-sm"
          >
            Clear
          </button>
          <button
            id="preview-cover"
            type="button"
            phx-click="preview"
            phx-target={@myself}
            disabled={!(@picks.embed || @picks.folder)}
            phx-disable-with="Working out the changes…"
            class="btn btn-primary btn-sm"
          >
            Preview changes
          </button>
        </div>
      </div>

      <%!-- Much shorter than the gallery it replaces: bring it into view. --%>
      <div :if={@plan} id={"#{@id}-preview"} phx-hook=".ShowPreview">
        <.tag_preview plan={@plan} target={@myself} />
      </div>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".ShowPreview">
        export default {
          mounted() {
            requestAnimationFrame(() => this.el.scrollIntoView({ behavior: "smooth", block: "nearest" }))
          }
        }
      </script>

      <.art_viewer
        :if={@viewer != nil and @choices != []}
        id={"#{@id}-viewer"}
        choices={@choices}
        picks={@picks}
        viewer={@viewer}
        title={@title}
        myself={@myself}
      />
    </section>
    """
  end

  attr :id, :string, required: true
  attr :choices, :list, required: true
  attr :picks, :map, required: true
  attr :viewer, :map, required: true
  attr :title, :string, required: true
  attr :myself, :any, required: true

  # Full screen: the cover as large as it'll go, beside the current one,
  # or swiped over it; arrows (and ←/→) step through every cover found,
  # 1/2/3 switch views, Esc closes.
  defp art_viewer(assigns) do
    choices = assigns.choices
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
      aria-label={"Covers for #{@title}"}
      phx-hook=".ArtViewer"
      phx-target={@myself}
      data-mode={@viewer.mode}
      tabindex="-1"
      class="fixed inset-0 z-50 flex flex-col bg-black/90 text-white outline-none"
    >
      <header class="flex flex-wrap items-center gap-3 px-4 py-3">
        <div class="min-w-0 flex-1">
          <p class="truncate font-medium">{@title}</p>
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
            phx-click="view-mode"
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
          :for={{target, label} <- [{"embed", "Files"}, {"folder", "Folder"}, {"both", "Both"}]}
          id={"#{@id}-use-#{target}"}
          phx-click="pick"
          phx-value-for={target}
          phx-value-sha={@shown.sha256}
          phx-target={@myself}
          class="btn btn-sm btn-primary"
        >
          Use for {String.downcase(label)}
        </button>

        <span :if={@shown.sha256 in picked(@picks)} class="badge badge-primary">Chosen</span>

        <button
          id={"#{@id}-close"}
          phx-click="view-close"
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
          phx-click="view-step"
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
          phx-click="view-step"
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
          :for={{choice, i} <- Enum.with_index(@choices)}
          phx-click="view"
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
            :if={@shown.sha256 in picked(@picks)}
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
            if (e.key === "ArrowLeft") { e.preventDefault(); send("view-step", {by: -1}) }
            else if (e.key === "ArrowRight") { e.preventDefault(); send("view-step", {by: 1}) }
            else if (e.key === "Escape") { e.preventDefault(); send("view-close", {}) }
            else if (e.key === "1") send("view-mode", {mode: "single"})
            else if (e.key === "2") send("view-mode", {mode: "side"})
            else if (e.key === "3") send("view-mode", {mode: "swipe"})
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
end
