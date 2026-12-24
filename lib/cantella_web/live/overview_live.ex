defmodule CantellaWeb.OverviewLive do
  @moduledoc """
  The dashboard (spec §11), after BookOrbit's (#169): a greeting, five
  widgets that draw what you have, and rows of covers: what's recently
  added, new for you, on its way, and closest to complete. What needs your
  attention is one count, opening the full list. Customising comes later.
  """
  use CantellaWeb, :live_view

  alias Cantella.{Activity, Authorization, Catalogue, Library}
  import CantellaWeb.CatalogueComponents
  import CantellaWeb.AttentionComponents

  alias CantellaWeb.Format

  # The least time between one check of what needs attention and the next.
  @cooldown_ms 2_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Library.subscribe_scans()
      Activity.subscribe()
      Cantella.Discogs.subscribe()
      Cantella.MusicBrainz.subscribe()
      Cantella.AcoustID.subscribe()
      Cantella.Artwork.subscribe()
      Cantella.RipLogs.subscribe()
      Cantella.ReplayGain.subscribe()
      Cantella.Catalogue.Grouping.subscribe()
      Cantella.Acquisition.subscribe()
      Cantella.LastFm.subscribe()
      Cantella.Tidal.subscribe()
      Cantella.AppleMusic.subscribe()
    end

    {:ok,
     socket
     |> assign(
       page_title: "Overview",
       cooling?: false,
       checking?: false,
       dirty?: false,
       checked?: false
     )
     |> load()
     |> remembered()
     |> check()
     |> load_slow()}
  end

  @impl true
  def handle_event("count-stages", _params, socket) do
    Cantella.StageCounts.refresh()
    {:noreply, put_flash(socket, :info, "Counting. This takes a few minutes on a big library.")}
  end

  # Scans finishing and inspection jobs ending are what change the numbers.
  @impl true
  def handle_info({:scan, _scan}, socket), do: {:noreply, refresh(socket)}
  def handle_info(:activity_changed, socket), do: {:noreply, refresh(socket)}
  def handle_info({:discogs, :changed}, socket), do: {:noreply, refresh(socket)}
  def handle_info({:musicbrainz, :changed}, socket), do: {:noreply, refresh(socket)}
  def handle_info({:acoustid, :changed}, socket), do: {:noreply, refresh(socket)}
  def handle_info({:lastfm, :changed}, socket), do: {:noreply, refresh(socket)}
  def handle_info({:tidal, :changed}, socket), do: {:noreply, refresh(socket)}
  def handle_info({:apple_music, :changed}, socket), do: {:noreply, refresh(socket)}
  def handle_info({:artwork, :changed}, socket), do: {:noreply, refresh(socket)}
  def handle_info({:rip_logs, :changed}, socket), do: {:noreply, refresh(socket)}
  def handle_info({:replaygain, :changed}, socket), do: {:noreply, refresh(socket)}
  def handle_info({:release_groups, :changed}, socket), do: {:noreply, refresh(socket)}
  def handle_info({:acquisition, :changed}, socket), do: {:noreply, refresh(socket)}

  # Ends a cool-down: reloads if something changed during it.
  def handle_info(:cooled, %{assigns: %{dirty?: true}} = socket),
    do: {:noreply, socket |> assign(:cooling?, false) |> refresh()}

  def handle_info(:cooled, socket), do: {:noreply, assign(socket, :cooling?, false)}

  def handle_info(_progress, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:attention, result, socket) do
    socket = assign(socket, :checking?, false)

    socket =
      case result do
        {:ok, found} -> socket |> assign(found) |> assign(:checked?, true)
        {:exit, _} -> socket
      end

    cond do
      socket.assigns.cooling? ->
        Process.send_after(self(), :cooled, @cooldown_ms)
        {:noreply, socket}

      # Something changed while the page's first check was running.
      socket.assigns.dirty? ->
        {:noreply, refresh(socket)}

      true ->
        {:noreply, socket}
    end
  end

  def handle_async(panel, {:ok, found}, socket) when panel in [:completeness, :new, :health],
    do: {:noreply, assign(socket, panel, found)}

  def handle_async(panel, {:exit, _}, socket) when panel in [:completeness, :new, :health],
    do: {:noreply, socket}

  # Jobs finish many times a second and a reload is not cheap, so the
  # first change reloads at once and the rest wait until that check is
  # done and a cool-down has passed.
  defp refresh(%{assigns: %{cooling?: false, checking?: false}} = socket),
    do: socket |> assign(:cooling?, true) |> load() |> check()

  defp refresh(socket), do: assign(socket, :dirty?, true)

  # What needs attention goes through the whole library, so it's worked
  # out beside the page, which shows without waiting for it.
  defp check(socket) do
    if connected?(socket) and socket.assigns.overview do
      scope = socket.assigns.current_scope

      socket
      |> assign(checking?: true, dirty?: false)
      |> start_async(:attention, fn ->
        Cantella.Recent.run({:attention, scope.user.id}, fn -> attention_of(scope) end)
      end)
    else
      assign(socket, cooling?: false, dirty?: false)
    end
  end

  # The last check, shown while this one runs.
  defp remembered(socket) do
    with true <- socket.assigns.overview != nil,
         {:ok, found} <- Cantella.Recent.get({:attention, socket.assigns.current_scope.user.id}) do
      socket |> assign(found) |> assign(:checked?, true)
    else
      _ -> socket
    end
  end

  # Slower still, as each goes through every artist's Discography; only
  # worked out when the page opens, each panel filling as it's ready.
  defp load_slow(socket) do
    socket = assign(socket, completeness: nil, new: nil, health: nil)

    if socket.assigns.overview do
      scope = socket.assigns.current_scope
      id = scope.user.id

      socket
      |> slow(:completeness, {:completeness, id}, fn ->
        ok!(Cantella.Discover.completeness(scope))
      end)
      |> slow(:new, {:discover_new, id}, fn -> ok!(Cantella.Discover.new(scope)) end)
      |> slow(:health, {:health, id}, fn -> ok!(Cantella.Catalogue.Health.report(scope)) end)
    else
      socket
    end
  end

  defp slow(socket, panel, key, fun) do
    socket =
      case Cantella.Recent.get(key) do
        {:ok, value} -> assign(socket, panel, value)
        :none -> socket
      end

    if connected?(socket),
      do: start_async(socket, panel, fn -> Cantella.Recent.run(key, fun) end),
      else: socket
  end

  defp ok!({:ok, found}), do: found

  defp load(socket) do
    scope = socket.assigns.current_scope

    if Authorization.can?(scope, :view_library) do
      {:ok, overview} = Library.overview(scope)
      {:ok, catalogue} = Catalogue.stats(scope)
      {:ok, recent_releases} = Catalogue.recent_releases(scope, 20)
      {:ok, added} = Catalogue.added_per_week(scope, 12)
      {:ok, coming} = Cantella.Acquisition.Wanting.coming(scope, 20)
      {:ok, roots} = Library.list_storage_roots(scope)
      {:ok, scans} = Library.latest_scans(scope)
      latest = Enum.map(roots, &{&1, scans[&1.id]})
      problems = latest |> Enum.map(fn {_root, scan} -> (scan && scan.problems_found) || 0 end)

      assign(socket,
        stages: Cantella.StageCounts.get(),
        downloads: if(Cantella.Acquisition.configured?(), do: Cantella.Acquisition.counts()),
        overview: overview,
        catalogue: catalogue,
        recent_releases: recent_releases,
        added: added,
        coming: coming,
        latest_scans: latest,
        scan_problems: Enum.sum(problems)
      )
    else
      assign(socket,
        stages: nil,
        overview: nil,
        recent_releases: [],
        added: [],
        coming: [],
        downloads: nil,
        latest_scans: [],
        scan_problems: 0
      )
    end
  end

  # The checks are independent and mostly waiting on the database, so they
  # run side by side.
  defp attention_of(scope) do
    can_edit = Authorization.can?(scope, :edit_library)

    [
      wrong_roots: fn -> ok!(Library.misplaced_files(scope)) end,
      tagging: fn -> Cantella.Tagging.attention() end,
      locked: fn -> Cantella.Tagging.Locks.attention() end,
      renames: fn -> Cantella.Renaming.attention() end,
      discogs: fn -> Cantella.Discogs.attention(scope) end,
      musicbrainz: fn -> Cantella.MusicBrainz.attention(scope) end,
      acoustid: fn -> Cantella.AcoustID.attention(scope) end,
      lastfm: fn -> Cantella.LastFm.attention(scope) end,
      tidal: fn -> Cantella.Tidal.attention(scope) end,
      apple_music: fn -> Cantella.AppleMusic.attention(scope) end,
      suggestions: fn -> Cantella.Suggestions.attention(scope) end,
      artwork: fn -> Cantella.Artwork.attention(scope) end,
      copies: fn -> Cantella.Conversion.Upkeep.out_of_date_count() end,
      rips: fn -> Cantella.RipLogs.attention() end,
      replaygain: fn -> Cantella.ReplayGain.attention() end,
      grouping: fn -> if can_edit, do: Cantella.Catalogue.Grouping.disagreements(), else: [] end,
      duplicate_artists: fn ->
        if can_edit, do: Cantella.Catalogue.ArtistMerge.attention(), else: []
      end,
      waiting_downloads: fn -> Cantella.Acquisition.waiting() end,
      backup: fn ->
        if Authorization.can?(scope, :manage_settings), do: Cantella.Backup.attention()
      end,
      missing_tracks: fn -> length(Cantella.Catalogue.MissingTracks.release_ids()) end,
      matches: fn ->
        scope |> Cantella.MatchReview.list() |> Enum.frequencies_by(& &1.level)
      end,
      box_suggestions: fn -> length(Cantella.BoxSets.suggestions()) end,
      upgrades: fn -> Cantella.Acquisition.Upgrades.notices() end,
      recycle_waiting: fn -> Cantella.Library.RecycleBin.waiting() end
    ]
    |> Task.async_stream(fn {name, check} -> {name, check.()} end,
      max_concurrency: 4,
      timeout: :timer.minutes(2)
    )
    |> Map.new(fn {:ok, found} -> found end)
  end

  @impl true
  def render(assigns) do
    # Only once the checks are in: the count reads what they found.
    ready? = assigns.overview && assigns.checked?

    assigns =
      assigns
      |> assign(:attention_total, ready? && attention_total(assigns))
      |> assign(:attention_levels, ready? && attention_levels(assigns))

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      socket={@socket}
      nav={assigns[:nav]}
      wide
    >
      <.header eyebrow="Dashboard" icon="hero-sparkles">
        <span
          id="greeting"
          phx-hook=".Greeting"
          data-name={@current_scope.user.username}
          class="[&_b]:text-primary"
        >
          Welcome back, <b>{@current_scope.user.username}</b>
        </span>
      </.header>

      <div :if={!@overview} id="overview-loading" class="space-y-3" aria-live="polite">
        <p class="text-sm text-muted">
          <.icon name="hero-arrow-path" class="size-4 motion-safe:animate-spin" />
          Loading your library… this can take a few seconds.
        </p>
        <div class="flex gap-4">
          <div :for={_ <- 1..4} class="skeleton h-32 w-56 rounded-box" />
        </div>
      </div>

      <div :if={@overview} class="space-y-6">
        <.start_here
          step={@checked? && next_step(assigns)}
          total={@attention_levels && @attention_levels.wrong + @attention_levels.differs}
        />
        <%!-- One row that scrolls sideways, however many widgets there are. --%>
        <.widgets_row
          attention_total={@attention_total}
          attention_levels={@attention_levels}
          added={@added}
          catalogue={@catalogue}
          checked?={@checked?}
          completeness={@completeness}
          current_scope={@current_scope}
          health={@health}
          latest_scans={@latest_scans}
          overview={@overview}
        />

        <.stage_counts stages={@stages} />

        <.needs_attention
          :if={@checked?}
          attention_total={@attention_total}
          attention_levels={@attention_levels}
          matches={assigns[:matches] || %{}}
          acoustid={@acoustid}
          apple_music={@apple_music}
          artwork={@artwork}
          backup={@backup}
          box_suggestions={@box_suggestions}
          checked?={@checked?}
          copies={@copies}
          current_scope={@current_scope}
          discogs={@discogs}
          duplicate_artists={@duplicate_artists}
          grouping={@grouping}
          lastfm={@lastfm}
          locked={@locked}
          missing_tracks={@missing_tracks}
          musicbrainz={@musicbrainz}
          overview={@overview}
          recycle_waiting={@recycle_waiting}
          renames={@renames}
          replaygain={@replaygain}
          rips={@rips}
          scan_problems={@scan_problems}
          suggestions={@suggestions}
          tagging={@tagging}
          tidal={@tidal}
          upgrades={@upgrades}
          waiting_downloads={@waiting_downloads}
          wrong_roots={@wrong_roots}
        />

        <.cover_row
          :if={@recent_releases != []}
          id="recently-added"
          icon="hero-sparkles"
          title="Recently added"
          count={length(@recent_releases)}
          navigate={~p"/releases"}
          i={5}
        >
          <div
            :for={release <- @recent_releases}
            class="w-40 shrink-0 snap-start"
          >
            <.release_card release={release} />
          </div>
        </.cover_row>

        <%= if (new = @new) && new != [] do %>
          <.cover_row
            id="new-for-you"
            icon="hero-gift"
            title="New for you"
            count={Enum.sum_by(new, &length(&1.entries))}
            navigate={~p"/discover?tab=new"}
            i={6}
          >
            <.link
              :for={{artist, entry} <- for(%{artist: a, entries: es} <- new, e <- es, do: {a, e})}
              navigate={~p"/discover?tab=new"}
              class="group w-40 shrink-0 snap-start"
            >
              <.discography_cover thumb={entry.item.thumb} title={entry.item.title} />
              <p class="mt-2 truncate text-sm font-medium">{entry.item.title}</p>
              <p class="truncate text-xs text-muted">{artist.name}</p>
            </.link>
          </.cover_row>
        <% end %>

        <.coming_row coming={@coming} downloads={@downloads} />

        <%= if (score = @completeness) && score.artists != [] do %>
          <.cover_row
            id="closest-to-complete"
            icon="hero-chart-pie"
            title="Closest to complete"
            count={length(score.artists)}
            navigate={~p"/discover?tab=gaps"}
            i={8}
          >
            <.link
              :for={%{artist: artist} = score <- Enum.take(score.artists, 12)}
              navigate={~p"/artists/#{artist.id}"}
              class="group w-36 shrink-0 snap-start text-center"
            >
              <.artist_portrait
                name={artist.name}
                score={score}
                class="mx-auto size-24"
                text="text-3xl"
              />
              <p class="mt-3 truncate text-sm font-medium">{artist.name}</p>
              <p class="text-xs text-muted">
                {score.owned} of {score.total} albums
              </p>
            </.link>
          </.cover_row>
        <% end %>
      </div>
    </Layouts.app>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".Greeting">
      export default {
        mounted() { this.greet() },
        updated() { this.greet() },
        greet() {
          const hour = new Date().getHours()
          const part = hour < 5 ? "Good night" : hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
          const name = document.createElement("b")
          name.textContent = this.el.dataset.name
          this.el.replaceChildren(part + ", ", name)
        }
      }
    </script>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".CountUp">
      export default {
        mounted() {
          const to = Number(this.el.dataset.value)
          if (!to || window.cantellaReduceMotion?.()) return
          const format = new Intl.NumberFormat()
          const start = performance.now(), length = 900
          const step = (now) => {
            const t = Math.min(1, (now - start) / length)
            this.el.textContent = format.format(Math.round(to * (1 - Math.pow(1 - t, 3))))
            if (t < 1) requestAnimationFrame(step)
          }
          requestAnimationFrame(step)
        }
      }
    </script>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".WidgetRow">
      export default {
        mounted() {
          this.track = this.el.querySelector("[data-track]")
          this.buttons = this.el.querySelectorAll("[data-step]")
          this.nav = this.el.querySelector("[data-nav]")
          this.buttons.forEach((button) =>
            button.addEventListener("click", () => this.step(Number(button.dataset.step))))
          this.sync = () => this.update()
          this.track.addEventListener("scroll", this.sync, {passive: true})
          window.addEventListener("resize", this.sync)
          this.update()
        },
        updated() { this.update() },
        destroyed() { window.removeEventListener("resize", this.sync) },
        // By one widget: its width and the gap after it.
        step(direction) {
          const first = this.track.firstElementChild
          if (!first) return
          const gap = parseFloat(getComputedStyle(this.track).columnGap) || 0
          this.track.scrollBy({
            left: direction * (first.getBoundingClientRect().width + gap),
            behavior: window.cantellaReduceMotion?.() ? "auto" : "smooth"
          })
        },
        // Each button stops when there is nothing further that way.
        update() {
          const {scrollLeft, scrollWidth, clientWidth} = this.track
          const overflowing = scrollWidth - clientWidth > 1
          this.nav.classList.toggle("hidden", !overflowing)
          this.buttons[0].disabled = scrollLeft <= 1
          this.buttons[1].disabled = scrollLeft + clientWidth >= scrollWidth - 1
        }
      }
    </script>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".CoverRow">
      export default {
        mounted() {
          const track = this.el.querySelector("[data-track]")
          this.el.querySelectorAll("[data-scroll]").forEach((button) =>
            button.addEventListener("click", () =>
              track.scrollBy({
                left: Number(button.dataset.scroll) * track.clientWidth * 0.8,
                behavior: window.cantellaReduceMotion?.() ? "auto" : "smooth"
              })))
        }
      }
    </script>
    """
  end

  defp count(counts, statuses), do: statuses |> Enum.map(&Map.get(counts, &1, 0)) |> Enum.sum()

  # Nothing moves by itself: an Admin moves a Release's files from Storage
  # Roots, and it needs a root that holds their kind.
  defp wrong_library_detail(wrong_roots) do
    stuck =
      for %{wanted: wanted, destinations: []} <- wrong_roots,
          do: if(wanted == "lossless", do: "lossy", else: "lossless")

    moving =
      "Lossy files in a Lossless library, or lossless ones in a Lossy one. Nothing moves by itself: an Admin can move them in Settings → Storage Roots."

    case Enum.uniq(stuck) do
      [] ->
        moving

      kinds ->
        "#{moving} No Storage Root holds #{Enum.join(kinds, " or ")} audio, so add one first."
    end
  end

  defp ordered_stages(%{stages: stages}),
    do: Enum.map(Cantella.Issues.stages(), &{&1, stages[&1]})

  defp done(%{total: total, stages: stages}),
    do: max(total - (stages |> Map.values() |> Enum.map(&length/1) |> Enum.sum()), 0)

  defp stage_hint(:shape), do: "check you have the right files"
  defp stage_hint(:tags), do: "link them and fix their tags"
  defp stage_hint(:finishing), do: "names, artwork and ReplayGain"

  defp health_check("tags"), do: "Tags incomplete"
  defp health_check("links"), do: "Not linked"
  defp health_check("artwork"), do: "Art problems"
  defp health_check("replaygain"), do: "ReplayGain out of date"
  defp health_check("rips"), do: "Differ from rip log"
  defp health_check("matches"), do: "Links that look wrong"

  attr :id, :string, required: true
  attr :icon, :string, required: true
  attr :title, :string, required: true
  attr :i, :integer, default: 0, doc: "its place in turn, for the rise-in"
  slot :inner_block, required: true

  # One of the dashboard's widgets: a number drawn as something.
  defp widget(assigns) do
    ~H"""
    <section
      id={@id}
      class="animate-rise relative w-64 shrink-0 snap-start overflow-hidden rounded-2xl border border-base-300 bg-base-200/70 p-5 backdrop-blur"
      style={"--i: #{@i}"}
    >
      <h2 class="mb-3 flex items-center gap-2 text-sm font-semibold">
        <.icon name={@icon} class="size-4 text-primary" /> {@title}
      </h2>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :id, :string, required: true
  attr :value, :integer, required: true

  # A number that counts up to itself as the page opens.
  defp count_up(assigns) do
    ~H"""
    <span id={@id} phx-hook=".CountUp" data-value={@value}>{Format.count(@value)}</span>
    """
  end

  attr :percent, :integer, required: true
  attr :size, :string, default: "size-32"
  slot :inner_block, required: true

  # A ring drawn round to `percent`, with its middle filled in.
  defp ring(assigns) do
    ~H"""
    <div class={["relative mx-auto grid place-items-center", @size]}>
      <svg viewBox="0 0 120 120" class="absolute inset-0 -rotate-90">
        <circle cx="60" cy="60" r="52" class="fill-none stroke-base-300" stroke-width="10" />
        <circle
          cx="60"
          cy="60"
          r="52"
          pathLength="100"
          class="animate-draw fill-none stroke-primary drop-shadow-[0_0_6px_var(--color-primary)]"
          stroke-width="10"
          stroke-linecap="round"
          stroke-dasharray="100"
          stroke-dashoffset={100 - @percent}
        />
      </svg>
      <div class="relative">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :icon, :string, required: true
  attr :title, :string, required: true
  attr :count, :integer, required: true
  attr :navigate, :string, required: true
  attr :i, :integer, default: 0
  attr :rest, :global
  slot :meta
  slot :inner_block, required: true

  # A titled row of covers that scrolls sideways.
  defp cover_row(assigns) do
    ~H"""
    <section
      id={@id}
      phx-hook=".CoverRow"
      class="animate-rise rounded-2xl border border-base-300 bg-base-200/40 p-4"
      style={"--i: #{@i}"}
      {@rest}
    >
      <div class="mb-3 flex items-center gap-3">
        <span class="grid size-8 place-items-center rounded-lg border border-base-300 bg-base-200 text-primary">
          <.icon name={@icon} class="size-4" />
        </span>
        <.link navigate={@navigate} class="font-semibold hover:underline">{@title}</.link>
        <span class="badge badge-sm badge-ghost tabular-nums">{@count}</span>
        <span :if={@meta != []} class="text-xs text-muted">{render_slot(@meta)}</span>
        <div class="ml-auto flex gap-1">
          <button
            type="button"
            data-scroll="-1"
            class="btn btn-ghost btn-xs btn-square"
            aria-label="Back"
          >
            <.icon name="hero-chevron-left" class="size-4" />
          </button>
          <button
            type="button"
            data-scroll="1"
            class="btn btn-ghost btn-xs btn-square"
            aria-label="On"
          >
            <.icon name="hero-chevron-right" class="size-4" />
          </button>
        </div>
      </div>
      <div
        data-track
        class="-mx-1 flex snap-x gap-4 overflow-x-auto scroll-smooth px-1 pb-2 [scrollbar-width:none]"
      >
        {render_slot(@inner_block)}
      </div>
    </section>
    """
  end

  attr :thumb, :string, default: nil
  attr :title, :string, required: true

  # A cover from a Discography: grey until you look at it.
  defp discography_cover(assigns) do
    ~H"""
    <div class="cover-lift relative aspect-square overflow-hidden rounded-box bg-base-300">
      <img
        :if={@thumb}
        src={@thumb}
        alt={@title}
        loading="lazy"
        class="size-full object-cover grayscale transition duration-300 group-hover:grayscale-0"
      />
      <div :if={!@thumb} class="grid size-full place-items-center text-base-content/30">
        <.icon name="hero-musical-note" class="size-1/3" />
      </div>
    </div>
    """
  end

  defp family_rows(families) do
    [
      {:lossless, "Lossless", families.lossless},
      {:hires, "Hi-res", families.hires},
      {:lossy, "Lossy", families.lossy}
    ]
  end

  defp family_bg(:lossless), do: "bg-(--color-lossless)"
  defp family_bg(:hires), do: "bg-(--color-hires)"
  defp family_bg(:lossy), do: "bg-(--color-lossy)"

  defp percent_of(_part, 0), do: 0
  defp percent_of(part, whole), do: round(part / whole * 100)

  # A week's bar, against the busiest week; an empty week still shows a sliver.
  defp bar_height(n, weeks) do
    most = weeks |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0 end)
    if most == 0, do: 4, else: max(4, round(n / most * 100))
  end

  defp downloading(nil), do: 0
  defp downloading(counts), do: count(counts, [:queued, :downloading, :paused])

  attr :scan, :any, required: true

  defp scan_icon(%{scan: %{status: status}} = assigns) when status in [:queued, :running] do
    ~H"""
    <span class="loading loading-spinner loading-sm shrink-0 text-primary"></span>
    """
  end

  defp scan_icon(%{scan: %{status: :failed}} = assigns) do
    ~H"""
    <.icon name="hero-exclamation-triangle" class="size-5 shrink-0 text-error" />
    """
  end

  defp scan_icon(%{scan: %{status: :completed}} = assigns) do
    ~H"""
    <.icon name="hero-check-circle" class="size-5 shrink-0 text-success" />
    """
  end

  defp scan_icon(assigns) do
    ~H"""
    <.icon name="hero-minus-circle" class="size-5 shrink-0 text-base-content/40" />
    """
  end

  defp scan_brief(nil), do: "Never scanned"
  defp scan_brief(%{status: :queued}), do: "Scan queued"
  defp scan_brief(%{status: :running}), do: "Scanning…"
  defp scan_brief(%{status: :failed}), do: "Last Scan failed"

  defp scan_brief(%{status: :completed} = scan),
    do: "Scanned #{Calendar.strftime(scan.finished_at, "%-d %b")}"

  defp scan_summary(nil), do: "Never scanned"
  defp scan_summary(%{status: :queued}), do: "Scan queued"
  defp scan_summary(%{status: :running}), do: "Scanning…"
  defp scan_summary(%{status: :failed, error: error}), do: "Last Scan failed: #{error}"

  defp scan_summary(%{status: :completed} = scan) do
    files = ngettext("1 Audio File", "%{count} Audio Files", scan.files_seen)
    "Scanned #{Format.datetime(scan.finished_at)} · #{files}"
  end

  # The one thing to do first: the worst level before the others, and within a
  # level the quickest jobs ahead of the slow ones, each a button or two. Nil
  # when none of them is waiting.
  defp next_step(assigns) do
    matches = assigns[:matches] || %{}

    [
      {"musicbrainz-conflicts", assigns.musicbrainz.conflicts.count, "MusicBrainz link conflicts",
       "Each one is a single button: pick the release that matches your files.",
       ~p"/releases/conflicts/musicbrainz"},
      {"discogs-conflicts", assigns.discogs.conflicts.count, "Discogs link conflicts",
       "Each one is a single button: pick the entry that matches your files.",
       ~p"/releases/conflicts/discogs"},
      {"matches-wrong", Map.get(matches, :error, 0), "Matches that look wrong",
       "An album is linked to a release that disagrees with it. Look for a better one.",
       ~p"/releases/matches"},
      {"grouping", length(assigns.grouping), "Editions to sort out",
       "Cantella isn't sure which albums these are. Open the first and say.",
       assigns.grouping |> List.first() |> grouping_path()},
      {"missing-tracks", assigns.missing_tracks, "Albums with tracks missing",
       "Add the files, or say that's all you have.", ~p"/releases?check=missing_tracks"},
      {"suggested-values", length(assigns.suggestions.values), "Suggested tag fixes",
       "Cantella has worked out better values. Nothing changes until you approve.",
       ~p"/releases/suggestions"}
    ]
    |> Enum.filter(fn {_id, count, _title, _hint, path} -> count > 0 and path end)
    |> Enum.sort_by(fn {id, _count, _title, _hint, _path} ->
      Cantella.Severity.rank(Cantella.Severity.of_id(id))
    end)
    |> List.first()
    |> case do
      nil -> nil
      {_id, count, title, hint, path} -> {count, title, hint, path}
    end
  end

  defp level_text(:wrong), do: "text-error"
  defp level_text(:differs), do: "text-warning"
  defp level_text(:note), do: "text-muted"

  defp grouping_path(nil), do: nil
  defp grouping_path(%{releases: releases}), do: ~p"/releases/#{elem(releases, 0).id}"

  attr :step, :any, required: true, doc: "`next_step/1`, nil, or false while checking"
  attr :total, :any, required: true

  defp start_here(assigns) do
    ~H"""
    <div
      :if={@step}
      id="start-here"
      class="flex flex-wrap items-center gap-3 rounded-box border border-primary/30 bg-primary/5 p-4"
    >
      <.icon name="hero-arrow-right-circle" class="size-6 shrink-0 text-primary" />
      <div class="min-w-0">
        <p class="font-semibold">
          Start here: {elem(@step, 1)} ({elem(@step, 0)})
        </p>
        <p class="text-sm text-muted">
          {elem(@step, 2)} Then come back: the number goes down as you go ({@total} things in all).
        </p>
      </div>
      <.link id="start-here-open" navigate={elem(@step, 3)} class="btn btn-primary btn-sm ml-auto">
        Open
      </.link>
    </div>
    """
  end

  # Every Needs you row's count, by the id of its row, so they can be
  # graded: `{id, count}`.
  defp attention_counts(assigns) do
    o = assigns.overview
    t = assigns.tagging
    d = assigns.discogs
    mb = assigns.musicbrainz
    flag = fn on? -> if(on?, do: 1, else: 0) end
    matches = Map.get(assigns, :matches) || %{}

    [
      {"missing", o.missing},
      {"unreadable", o.unreadable},
      {"no-snapshot", o.no_snapshot},
      {"audio-changed", o.audio_changed},
      {"damaged-audio", o.damaged_audio},
      {"possible-moves", o.possible_moves},
      {"duplicates", o.duplicates},
      {"misplaced", o.misplaced},
      {"not-in-album", o.not_in_album},
      {"unwritten", t.unwritten.count},
      {"ready-to-write", t.ready.count},
      {"tag-conflicts", t.conflicts.count},
      {"locked-changed", assigns.locked.count},
      {"interrupted-renames", assigns.renames.count},
      {"scan-problems", assigns.scan_problems},
      {"discogs-candidates", d.candidates.count},
      {"discogs-editions", d.editions.count},
      {"discogs-conflicts", d.conflicts.count},
      {"grouping", length(assigns.grouping)},
      {"suggested-values",
       length(assigns.suggestions.values) + length(assigns.suggestions.grouping)},
      {"discogs-failing", flag.(d.failing)},
      {"musicbrainz-editions", mb.editions.count},
      {"musicbrainz-conflicts", mb.conflicts.count},
      {"musicbrainz-failing", flag.(mb.failing)},
      {"acoustid-doubtful",
       assigns.acoustid.doubtful.count + Map.get(assigns.acoustid, :unplaced, %{count: 0}).count},
      {"acoustid-failing", flag.(assigns.acoustid.failing)},
      {"lastfm-refused", flag.(assigns.lastfm.refused)},
      {"tidal-refused", flag.(assigns.tidal.refused)},
      {"apple-music-refused", flag.(assigns.apple_music.refused)},
      {"artwork", assigns.artwork.count},
      {"copies", assigns.copies},
      {"rips", assigns.rips.count},
      {"rip-mismatches", assigns.rips.mismatches},
      {"rip-disagreements", assigns.rips.disagreements},
      {"rips-unread", assigns.rips.unread},
      {"replaygain-missing", length(assigns.replaygain.missing)},
      {"replaygain-outdated", length(assigns.replaygain.outdated)},
      {"downloads", length(assigns.waiting_downloads)},
      {"backup", flag.(assigns.backup)},
      {"upgraded-", length(assigns.upgrades)},
      {"recycle-bin", length(assigns.recycle_waiting)},
      {"missing-tracks", assigns.missing_tracks},
      {"matches-wrong", Map.get(matches, :error, 0)},
      {"matches-differs", Map.get(matches, :warning, 0)},
      {"box-sets", assigns.box_suggestions},
      {"duplicate-artists", length(assigns.duplicate_artists)}
    ]
  end

  defp attention_total(assigns),
    do: assigns |> attention_counts() |> Enum.sum_by(&elem(&1, 1))

  # How many of the things to look at are of each level.
  defp attention_levels(assigns) do
    counts = Enum.group_by(attention_counts(assigns), &Cantella.Severity.of_id(elem(&1, 0)))

    Map.new(Cantella.Severity.levels(), fn level ->
      {level, counts |> Map.get(level, []) |> Enum.sum_by(&elem(&1, 1))}
    end)
  end

  defp widgets_row(assigns) do
    ~H"""
    <div id="widgets-row" phx-hook=".WidgetRow" class="group/row relative">
      <div
        data-nav
        class="absolute right-2 top-2 z-10 flex gap-0.5 rounded-full border border-base-300 bg-base-200/90 p-0.5 opacity-0 backdrop-blur transition-opacity group-hover/row:opacity-100 group-focus-within/row:opacity-100"
      >
        <button
          type="button"
          data-step="-1"
          class="btn btn-ghost btn-xs btn-circle disabled:bg-transparent disabled:opacity-30"
          aria-label="Back"
        >
          <.icon name="hero-chevron-left" class="size-4" />
        </button>
        <button
          type="button"
          data-step="1"
          class="btn btn-ghost btn-xs btn-circle disabled:bg-transparent disabled:opacity-30"
          aria-label="On"
        >
          <.icon name="hero-chevron-right" class="size-4" />
        </button>
      </div>
      <div
        id="widgets"
        data-track
        class="flex snap-x snap-proximity gap-4 overflow-x-auto pb-2 [scrollbar-width:none] [&::-webkit-scrollbar]:hidden"
      >
        <.library_widget
          catalogue={@catalogue}
          current_scope={@current_scope}
          latest_scans={@latest_scans}
          overview={@overview}
        />

        <.formats_widget overview={@overview} />

        <.completeness_widget completeness={@completeness} />

        <.health_widget health={@health} />

        <.added_widget added={@added} />

        <.attention_widget
          attention_total={@attention_total}
          attention_levels={@attention_levels}
          checked?={@checked?}
        />
      </div>
    </div>
    """
  end

  defp stage_counts(assigns) do
    ~H"""
    <section id="stage-counts" class="panel bg-base-200/60">
      <div class="flex flex-wrap items-center gap-2">
        <h2 class="font-semibold">What's left, album by album</h2>
        <span :if={@stages} class="text-xs text-muted">
          counted {Format.datetime(@stages.at)}
        </span>
        <button id="stage-counts-refresh" phx-click="count-stages" class="btn btn-xs ml-auto">
          {if @stages, do: "Count again", else: "Count now"}
        </button>
      </div>
      <p :if={!@stages} class="mt-2 text-sm text-muted">
        Not counted yet. Press Count now; it takes a few minutes on a big library.
      </p>
      <div :if={@stages} class="mt-3 grid grid-cols-2 gap-3 sm:grid-cols-4">
        <.link
          :for={{stage, ids} <- ordered_stages(@stages)}
          id={"stage-#{stage}"}
          navigate={~p"/releases?#{[stage: stage]}"}
          class="rounded-box border border-base-300 p-3 hover:border-primary"
        >
          <p class="text-2xl font-semibold tabular-nums">{length(ids)}</p>
          <p class="text-sm">{Cantella.Issues.stage_name(stage)}</p>
          <p class="text-xs text-muted">{stage_hint(stage)}</p>
        </.link>
        <div id="stage-done" class="rounded-box border border-base-300 p-3">
          <p class="text-2xl font-semibold tabular-nums text-success">{done(@stages)}</p>
          <p class="text-sm">Done</p>
          <p class="text-xs text-muted">nothing left to fix</p>
          <.link
            :if={@stages.finished != []}
            id="stage-finished"
            navigate={~p"/releases?stage=finished"}
            class="link link-hover text-xs"
          >
            {length(@stages.finished)} finished this week
          </.link>
        </div>
      </div>
      <p :if={@stages} class="mt-2 text-xs text-muted">
        Each album is counted once, at the first stage it still needs work in. Work from left to right.
      </p>
    </section>
    """
  end

  defp needs_attention(assigns) do
    ~H"""
    <section :if={@checked?} id="needs-attention" class="panel hidden bg-base-200/60">
      <div class="mb-2 flex items-center justify-between gap-2">
        <h2 class="font-semibold">Needs attention</h2>
        <span
          :if={@attention_total > 0}
          class="rounded-full bg-warning/15 px-2 py-0.5 text-xs font-medium text-warning"
        >
          {ngettext("1 item", "%{count} items", @attention_total)}
        </span>
      </div>
      <p :if={@attention_total == 0} class="text-sm text-muted">
        Nothing needs your attention.
      </p>
      <ul class="flex flex-col">
        <li
          :for={level <- Cantella.Severity.levels()}
          :if={@attention_levels[level] > 0}
          id={"attention-level-#{level}"}
          style={"order: #{Cantella.Severity.rank(level) * 10}"}
          class="pt-3 pb-1 first:pt-0"
        >
          <p class="flex flex-wrap items-baseline gap-2">
            <span class={["font-semibold", level_text(level)]}>
              {Cantella.Severity.label(level)} · {@attention_levels[level]}
            </span>
            <span class="text-xs text-muted">{Cantella.Severity.meaning(level)}</span>
          </p>
        </li>
        <.file_attention overview={@overview} wrong_roots={@wrong_roots} />
        <.tagging_attention
          tagging={@tagging}
          locked={@locked}
          renames={@renames}
          discogs={@discogs}
          musicbrainz={@musicbrainz}
          acoustid={@acoustid}
          suggestions={@suggestions}
        />
        <.upkeep_attention
          matches={assigns[:matches] || %{}}
          artwork={@artwork}
          rips={@rips}
          upgrades={@upgrades}
          backup={@backup}
          recycle_waiting={@recycle_waiting}
          waiting_downloads={@waiting_downloads}
          replaygain={@replaygain}
          box_suggestions={@box_suggestions}
          missing_tracks={@missing_tracks}
          copies={@copies}
        />
        <.source_attention
          discogs={@discogs}
          musicbrainz={@musicbrainz}
          grouping={@grouping}
          duplicate_artists={@duplicate_artists}
          acoustid={@acoustid}
          lastfm={@lastfm}
          tidal={@tidal}
          apple_music={@apple_music}
          overview={@overview}
          scan_problems={@scan_problems}
          current_scope={@current_scope}
        />
      </ul>
    </section>
    """
  end

  defp library_widget(assigns) do
    ~H"""
    <.widget id="widget-library" icon="hero-musical-note" title="Library" i={0}>
      <p class="text-4xl font-semibold tabular-nums">
        <.count_up id="count-albums" value={@catalogue.releases} />
      </p>
      <p class="text-sm text-muted">
        {ngettext("album", "albums", @catalogue.releases)} by
        <span id="stat-artists">{Format.count(@catalogue.artists)}</span>
        {ngettext("artist", "artists", @catalogue.artists)}
      </p>
      <p class="mt-3 text-xs text-muted">
        <span id="stat-tracks">{Format.count(@catalogue.tracks)}</span>
        tracks · <span id="health-playing-time">{Format.playing_time(@overview.duration_ms)}</span>
        · <span id="stat-storage">{Format.size(@overview.size)}</span>
      </p>
      <ul id="library-activity" class="mt-3 space-y-1 text-xs">
        <li :if={@latest_scans == []} class="text-muted">
          No Storage Roots yet.
          <.link
            :if={Authorization.can?(@current_scope, :manage_storage_roots)}
            navigate={~p"/settings/storage-roots"}
            class="link"
          >
            Add one
          </.link>
          to start.
        </li>
        <li
          :for={{root, scan} <- @latest_scans}
          id={"latest-scan-#{root.id}"}
          data-status={scan && scan.status}
          class="flex items-center gap-1.5 text-muted"
          title={scan_summary(scan)}
        >
          <.scan_icon scan={scan} />
          <span class="truncate">{root.name} · {scan_brief(scan)}</span>
        </li>
      </ul>
    </.widget>
    """
  end

  defp formats_widget(assigns) do
    ~H"""
    <.widget id="widget-formats" icon="hero-swatch" title="Formats" i={1}>
      <% families = family_rows(@overview.families) %>
      <p class="text-4xl font-semibold tabular-nums">
        <.count_up id="count-files" value={@overview.audio_files} />
      </p>
      <p id="health-audio-files" class="text-sm text-muted">
        files in {ngettext(
          "1 Storage Root",
          "%{count} Storage Roots",
          @overview.storage_roots
        )}
      </p>
      <div class="mt-4 flex h-2.5 overflow-hidden rounded-full bg-base-300">
        <span
          :for={{{key, _label, n}, i} <- Enum.with_index(families)}
          :if={n > 0}
          class={["animate-grow-x h-full", family_bg(key)]}
          style={"width: #{n / max(@overview.audio_files, 1) * 100}%; --i: #{i}"}
        />
      </div>
      <ul class="mt-3 space-y-1 text-xs">
        <li
          :for={{key, label, n} <- families}
          :if={n > 0}
          id={"family-#{key}"}
          class="flex items-center gap-2"
        >
          <span class={["size-2 rounded-full", family_bg(key)]} />
          <span class="flex-1 text-subtle">{label}</span>
          <span class="tabular-nums text-muted">{Format.count(n)}</span>
        </li>
      </ul>
      <p id="stat-artwork" class="mt-2 text-xs text-faint">
        Artwork in {@overview.with_artwork} of {Format.count(@overview.audio_files)} files
      </p>
    </.widget>
    """
  end

  defp completeness_widget(assigns) do
    ~H"""
    <.widget id="widget-completeness" icon="hero-chart-pie" title="Completeness" i={2}>
      <div :if={!@completeness} class="skeleton mx-auto size-28 rounded-full" />
      <div :if={score = @completeness}>
        <.ring percent={percent_of(score.owned, score.total)}>
          <span class="text-2xl font-semibold tabular-nums">
            {percent_of(score.owned, score.total)}%
          </span>
        </.ring>
        <p class="mt-3 text-center text-xs text-muted">
          {Format.count(score.owned)} of {Format.count(score.total)} studio albums by your artists
        </p>
        <.link
          navigate={~p"/discover?tab=gaps"}
          class="mt-1 block text-center text-xs text-primary hover:underline"
        >
          See the gaps →
        </.link>
      </div>
    </.widget>
    """
  end

  defp health_widget(assigns) do
    ~H"""
    <.widget id="widget-health" icon="hero-heart" title="Library health" i={3}>
      <div :if={!@health} class="skeleton mx-auto size-28 rounded-full" />
      <div :if={health = @health}>
        <p :if={is_nil(health.score)} id="health-none" class="text-sm text-muted">
          No Releases yet.
        </p>
        <div :if={health.score}>
          <.ring percent={health.score}>
            <span id="health-score" class="text-2xl font-semibold tabular-nums">
              {health.score}
            </span>
          </.ring>
          <ul class="mt-3 space-y-1 text-xs">
            <li
              :for={row <- health.checks}
              :if={MapSet.size(row.failing) > 0}
              id={"health-#{row.check}"}
              class="flex items-center gap-2"
            >
              <span class="flex-1 text-subtle">{health_check(row.check)}</span>
              <.link
                navigate={~p"/releases?#{[check: row.check]}"}
                class="tabular-nums text-primary hover:underline"
              >
                {MapSet.size(row.failing)}
              </.link>
            </li>
          </ul>
          <p
            :if={Enum.all?(health.checks, &(MapSet.size(&1.failing) == 0))}
            id="health-all-good"
            class="mt-3 text-center text-xs text-muted"
          >
            Nothing to fix.
          </p>
          <.link
            navigate={~p"/metadata"}
            class="mt-2 block text-center text-xs text-primary hover:underline"
          >
            See the details →
          </.link>
        </div>
      </div>
    </.widget>
    """
  end

  defp added_widget(assigns) do
    ~H"""
    <.widget id="widget-added" icon="hero-calendar-days" title="Added" i={4}>
      <div class="flex h-28 items-end gap-1">
        <span
          :for={{{week, n}, i} <- Enum.with_index(@added)}
          class="animate-grow-y flex-1 rounded-t bg-primary/80 hover:bg-primary"
          style={"height: #{bar_height(n, @added)}%; --i: #{i}"}
          title={"Week of #{Calendar.strftime(week, "%-d %b")}: #{ngettext("1 album", "%{count} albums", n)}"}
        />
      </div>
      <p class="mt-3 text-xs text-muted">
        {ngettext(
          "1 album in 12 weeks",
          "%{count} albums in 12 weeks",
          Enum.sum_by(@added, &elem(&1, 1))
        )}
      </p>
    </.widget>
    """
  end

  defp attention_widget(assigns) do
    assigns =
      assign(
        assigns,
        :actionable,
        assigns.attention_levels &&
          assigns.attention_levels.wrong + assigns.attention_levels.differs
      )

    ~H"""
    <.widget id="widget-attention" icon="hero-bell-alert" title="Needs you" i={5}>
      <p :if={!@checked?} id="needs-you-checking" class="text-sm text-muted">
        <.icon name="hero-arrow-path" class="size-4 motion-safe:animate-spin" /> Checking…
      </p>
      <button
        :if={@checked?}
        type="button"
        id="needs-you"
        phx-click={JS.toggle(to: "#needs-attention", in: "animate-rise", out: "opacity-0")}
        class="group block w-full text-left"
      >
        <p class={[
          "text-4xl font-semibold tabular-nums",
          @attention_levels && @attention_levels.wrong > 0 && "text-error",
          @attention_levels && @attention_levels.wrong == 0 && @actionable > 0 && "text-warning"
        ]}>
          <.count_up id="count-attention" value={@actionable} />
        </p>
        <p class="text-sm text-muted">
          {cond do
            @actionable == 0 and @attention_total == 0 -> "All clear"
            @actionable == 0 -> "Nothing needs action"
            true -> ngettext("thing to look at", "things to look at", @actionable)
          end}
        </p>
        <p :if={@attention_levels && @actionable > 0} id="attention-split" class="text-xs text-muted">
          {@attention_levels.wrong} wrong · {@attention_levels.differs} differ
        </p>
        <p :if={@attention_levels && @attention_levels.note > 0} class="text-xs text-faint">
          and {@attention_levels.note} {ngettext("note", "notes", @attention_levels.note)}
        </p>
        <p
          :if={@attention_total > 0}
          class="mt-3 text-xs text-primary group-hover:underline"
        >
          Show them →
        </p>
      </button>
    </.widget>
    """
  end

  defp coming_row(assigns) do
    ~H"""
    <.cover_row
      :if={@coming != [] or downloading(@downloads) > 0}
      id="coming"
      icon="hero-arrow-down-tray"
      title="Downloading & wanted"
      count={length(@coming)}
      navigate={~p"/wanted"}
      i={7}
    >
      <:meta>
        <span id="downloads-downloading" class="tabular-nums">{downloading(@downloads)}</span>
        downloading
      </:meta>
      <.link
        :for={%{wanted: wanted, thumb: thumb, download: download} <- @coming}
        id={"coming-#{wanted.id}"}
        navigate={if download, do: ~p"/downloads/#{download.id}", else: ~p"/wanted"}
        class="group w-40 shrink-0 snap-start"
      >
        <div class="relative">
          <.discography_cover thumb={thumb} title={wanted.title} />
          <div
            :if={download}
            class="absolute inset-x-2 bottom-2 h-1.5 overflow-hidden rounded-full bg-black/50"
          >
            <span
              class="block h-full bg-primary transition-[width]"
              style={"width: #{round((download.progress || 0) * 100)}%"}
            />
          </div>
        </div>
        <p class="mt-2 truncate text-sm font-medium">{wanted.title}</p>
        <p class="truncate text-xs text-muted">
          {wanted.artist.name} · {if download, do: "Downloading", else: "Wanted"}
        </p>
      </.link>
    </.cover_row>
    """
  end

  attr :overview, :any, required: true
  attr :wrong_roots, :any, required: true

  defp file_attention(assigns) do
    ~H"""
    <.attention
      :if={@overview.missing > 0}
      id="attention-missing"
      icon="hero-question-mark-circle"
      count={@overview.missing}
      title="Missing Audio Files"
      detail="A Scan no longer finds them. Their history is kept."
      navigate={~p"/library/files?filter=missing"}
      files={@overview.examples.missing}
    />
    <.attention
      :if={@overview.unreadable > 0}
      id="attention-unreadable"
      icon="hero-exclamation-triangle"
      count={@overview.unreadable}
      title="Unreadable Audio Files"
      detail="Their tags or audio details couldn't be read."
      navigate={~p"/library/files?filter=unreadable"}
      files={@overview.examples.unreadable}
    />
    <.attention
      :if={@overview.audio_changed > 0}
      id="attention-audio-changed"
      icon="hero-arrows-right-left"
      count={@overview.audio_changed}
      title="Audio changed"
      detail="A rescan found different audio at the same path. Check it's what you expect."
      navigate={~p"/library/files?filter=audio_changed"}
      files={@overview.examples.audio_changed}
    />
    <.attention
      :if={@overview.damaged_audio > 0}
      id="attention-damaged-audio"
      icon="hero-exclamation-triangle"
      count={@overview.damaged_audio}
      title="Damaged audio"
      detail="These no longer pass their integrity check. Put back a good copy from a backup."
      navigate={~p"/library/files?filter=damaged_audio"}
      files={@overview.examples.damaged_audio}
    />
    <.attention
      :if={@overview.possible_moves > 0}
      id="attention-possible-moves"
      icon="hero-arrow-right-circle"
      count={@overview.possible_moves}
      title="Possible moves"
      detail="New files with the same audio as missing ones. Say which they are, so they keep their history."
      navigate={~p"/library/files?filter=possible_moves"}
      files={@overview.examples.possible_moves}
    />
    <.attention
      :if={@overview.duplicates > 0}
      id="attention-duplicates"
      icon="hero-document-duplicate"
      count={@overview.duplicates}
      title="Duplicates"
      detail="Tracks held more than once in the same format and quality. Copies in other formats don't count."
      navigate={~p"/library/files?filter=duplicates"}
      files={@overview.examples.duplicates}
    />
    <.attention
      :if={@overview.misplaced > 0}
      id="attention-misplaced"
      icon="hero-arrows-right-left"
      count={@overview.misplaced}
      title="Files in the wrong library"
      detail={wrong_library_detail(@wrong_roots)}
      navigate={~p"/library/files?filter=misplaced"}
      files={@overview.examples.misplaced}
    />
    <.attention
      :if={@overview.not_in_album > 0}
      id="attention-not-in-album"
      icon="hero-question-mark-circle"
      count={@overview.not_in_album}
      title="Files in no album"
      detail="They have no album tag, so they aren't on any album page. Give each folder an album tag, or keep a disc image's cue sheet beside it."
      navigate={~p"/library/files?filter=not_in_album"}
      files={@overview.examples.not_in_album}
    />
    """
  end

  attr :tagging, :any, required: true
  attr :locked, :any, required: true
  attr :renames, :any, required: true
  attr :discogs, :any, required: true
  attr :musicbrainz, :any, required: true
  attr :acoustid, :any, required: true
  attr :suggestions, :any, required: true

  defp tagging_attention(assigns) do
    ~H"""
    <.tag_conflicts tagging={@tagging} />
    <.ready_to_write tagging={@tagging} />
    <.unwritten tagging={@tagging} />
    <.locked_changed locked={@locked} />
    <.attention
      :if={@renames.count > 0}
      id="attention-interrupted-renames"
      icon="hero-folder-arrow-down"
      count={@renames.count}
      title="Interrupted renames"
      detail="Cantella stopped part way through renaming. Finish or undo them."
      navigate={
        if @renames.count == 1,
          do: ~p"/renames/#{hd(@renames.examples).id}",
          else: ~p"/renames"
      }
    />
    <.discogs_candidates discogs={@discogs} />
    <.discogs_editions discogs={@discogs} />
    <.musicbrainz_editions musicbrainz={@musicbrainz} />
    <.acoustid_doubtful acoustid={@acoustid} />
    <.suggested_values suggestions={@suggestions} />
    """
  end

  attr :artwork, :any, required: true
  attr :rips, :any, required: true
  attr :upgrades, :any, required: true
  attr :backup, :any, required: true
  attr :recycle_waiting, :any, required: true
  attr :waiting_downloads, :any, required: true
  attr :replaygain, :any, required: true
  attr :box_suggestions, :any, required: true
  attr :missing_tracks, :any, required: true
  attr :copies, :any, required: true
  attr :matches, :map, default: %{}

  defp upkeep_attention(assigns) do
    ~H"""
    <.attention
      :if={Map.get(@matches, :error, 0) > 0}
      id="attention-matches-wrong"
      icon="hero-magnifying-glass"
      count={Map.get(@matches, :error, 0)}
      unit={{"album", "albums"}}
      title="Matches that look wrong"
      detail="An album is linked to a MusicBrainz release that disagrees with it. Look for a better one."
      navigate={~p"/releases/matches"}
    />
    <.attention
      :if={Map.get(@matches, :warning, 0) > 0}
      id="attention-matches-differs"
      icon="hero-magnifying-glass"
      count={Map.get(@matches, :warning, 0)}
      unit={{"album", "albums"}}
      title="Match details that differ"
      detail="The link looks right but a detail, such as a catalogue number, differs. Fix the tag or say it's fine."
      navigate={~p"/releases/matches"}
    />
    <.attention
      :if={@artwork.count > 0}
      id="attention-artwork"
      icon="hero-photo"
      count={@artwork.count}
      title="Artwork problems"
      detail={"Covers missing, in only one place, or disagreeing: #{Enum.map_join(@artwork.examples, ", ", & &1.release.title)}."}
      navigate={~p"/releases/artwork"}
    />
    <.attention
      :if={@rips.mismatches > 0}
      id="attention-rip-mismatches"
      icon="hero-exclamation-circle"
      count={@rips.mismatches}
      title="Audio differs from its rip log"
      detail={"Not what came off the disc any more: #{Enum.map_join(@rips.mismatch_examples, ", ", & &1.title)}."}
      navigate={~p"/releases/rips"}
    />
    <.attention
      :for={download <- @upgrades}
      id={"attention-upgraded-#{download.id}"}
      icon="hero-arrow-up-circle"
      count={1}
      title={"Upgraded: #{(download.release && download.release.title) || download.target_title}"}
      detail={"Now held better than the #{Cantella.Acquisition.Rules.quality_name(download.upgrade_from)} it was. Keep both, or move the lossy files to the Recycle Bin."}
      navigate={~p"/downloads/#{download.id}"}
    />
    <.attention
      :if={@backup}
      id="attention-backup"
      icon="hero-circle-stack"
      count={1}
      title="Backups"
      detail={@backup}
      navigate={~p"/settings/backups"}
    />
    <.attention
      :if={@recycle_waiting != []}
      id="attention-recycle-bin"
      icon="hero-trash"
      count={length(@recycle_waiting)}
      title="Waiting in the Recycle Bin"
      detail={"#{Enum.map_join(Enum.take(@recycle_waiting, 3), ", ", & &1.title)}: in the Recycle Bin for #{Cantella.Library.RecycleBin.days()} days or more. Empty or dismiss."}
      navigate={~p"/recycle-bin"}
    />
    <.attention
      :if={@waiting_downloads != []}
      id="attention-downloads"
      icon="hero-arrow-down-tray"
      count={length(@waiting_downloads)}
      title="Downloads waiting for you"
      detail={"Not a sure match, so not imported: #{Enum.join(Enum.take(@waiting_downloads, 3), ", ")}."}
      navigate={~p"/downloads"}
    />
    <.attention
      :if={@replaygain.missing != []}
      id="attention-replaygain-missing"
      icon="hero-speaker-wave"
      count={length(@replaygain.missing)}
      title="No ReplayGain"
      detail={"Measured, but their files have none, or only some: #{Enum.map_join(Enum.take(@replaygain.missing, 3), ", ", & &1.title)}."}
      navigate={~p"/releases/replaygain"}
    />
    <.attention
      :if={@replaygain.outdated != []}
      id="attention-replaygain-outdated"
      icon="hero-speaker-wave"
      count={length(@replaygain.outdated)}
      title="ReplayGain is out of date"
      detail={"ReplayGain 1, or more than 1 dB from what was measured: #{Enum.map_join(Enum.take(@replaygain.outdated, 3), ", ", & &1.title)}."}
      navigate={~p"/releases/replaygain"}
    />
    <.attention
      :if={@rips.disagreements > 0}
      id="attention-rip-disagreements"
      icon="hero-exclamation-circle"
      count={@rips.disagreements}
      title="No one else's rip agrees"
      detail={"AccurateRip or CTDB knows the disc, but no submission matches: #{Enum.map_join(@rips.disagreement_examples, ", ", & &1.title)}."}
      navigate={~p"/releases/rips"}
    />
    <.attention
      :if={@rips.unread > 0}
      id="attention-rips-unread"
      icon="hero-document-magnifying-glass"
      count={@rips.unread}
      title="Rip logs that can't be read"
      detail={"Not an EAC, XLD, whipper or dBpoweramp log Cantella knows: #{Enum.map_join(@rips.unread_examples, ", ", & &1.title)}."}
      navigate={~p"/releases/rips"}
    />
    <.attention
      :if={@box_suggestions > 0}
      id="attention-box-sets"
      icon="hero-archive-box"
      count={@box_suggestions}
      title="Folders that look like box sets"
      detail="Say whether each one is, so its albums are kept together."
      navigate={~p"/box-sets"}
    />
    <.attention
      :if={@missing_tracks > 0}
      id="attention-missing-tracks"
      icon="hero-puzzle-piece"
      count={@missing_tracks}
      title="Albums with tracks missing"
      detail="Their edition lists tracks your files don't have. Add them, or say that's all you have."
      navigate={~p"/releases?check=missing_tracks"}
    />
    <.attention
      :if={@rips.count > 0}
      id="attention-rips"
      icon="hero-exclamation-triangle"
      count={@rips.count}
      title="Rip problems"
      detail={"Their rip logs show read errors, Test and Copy disagreeing, or an edited log: #{Enum.map_join(@rips.examples, ", ", & &1.title)}."}
      navigate={~p"/releases/rips"}
    />
    <.attention
      :if={@copies > 0}
      id="attention-copies"
      icon="hero-arrow-path-rounded-square"
      count={@copies}
      title="Copies out of date"
      detail="Their originals' tags, cover or audio changed since they were made."
      navigate={~p"/conversions/copies"}
    />
    """
  end

  attr :discogs, :any, required: true
  attr :musicbrainz, :any, required: true
  attr :grouping, :any, required: true
  attr :duplicate_artists, :any, required: true
  attr :acoustid, :any, required: true
  attr :lastfm, :any, required: true
  attr :tidal, :any, required: true
  attr :apple_music, :any, required: true
  attr :overview, :any, required: true
  attr :scan_problems, :any, required: true
  attr :current_scope, :any, required: true

  defp source_attention(assigns) do
    ~H"""
    <.discogs_conflicts discogs={@discogs} />
    <.musicbrainz_conflicts musicbrainz={@musicbrainz} />
    <.grouping grouping={@grouping} />
    <.duplicate_artists duplicates={@duplicate_artists} />
    <.discogs_failing discogs={@discogs} />
    <.musicbrainz_failing musicbrainz={@musicbrainz} />
    <.acoustid_failing acoustid={@acoustid} />
    <.lastfm_refused lastfm={@lastfm} />
    <.tidal_refused tidal={@tidal} />
    <.apple_music_refused apple_music={@apple_music} />
    <.attention
      :if={@overview.no_snapshot > 0}
      id="attention-no-snapshot"
      icon="hero-shield-exclamation"
      count={@overview.no_snapshot}
      title="No Tag Snapshot"
      detail="Couldn't be snapshotted, so their tags won't be changed."
      navigate={~p"/library/files?filter=no_snapshot"}
      files={@overview.examples.no_snapshot}
    />
    <.attention
      :if={@scan_problems > 0}
      id="attention-scan-problems"
      icon="hero-folder-minus"
      count={@scan_problems}
      title="Scan Problems"
      detail="Folders or files a Scan couldn't read or didn't follow."
      navigate={
        Authorization.can?(@current_scope, :manage_storage_roots) &&
          ~p"/settings/storage-roots"
      }
    />
    """
  end
end
