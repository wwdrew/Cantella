defmodule CantellaWeb.OverviewLive do
  @moduledoc """
  The dashboard (spec §11): what do I have, what's happening, and what needs
  my attention. Customising the layout comes later.
  """
  use CantellaWeb, :live_view

  alias Cantella.{Activity, Authorization, Catalogue, Library}
  import CantellaWeb.CatalogueComponents

  alias CantellaWeb.Format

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
    end

    {:ok, socket |> assign(:page_title, "Overview") |> load()}
  end

  # Scans finishing and inspection jobs ending are what change the numbers.
  @impl true
  def handle_info({:scan, _scan}, socket), do: {:noreply, load(socket)}
  def handle_info(:activity_changed, socket), do: {:noreply, load(socket)}
  def handle_info({:discogs, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:musicbrainz, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:acoustid, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:artwork, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:rip_logs, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:replaygain, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:release_groups, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:acquisition, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info(_progress, socket), do: {:noreply, socket}

  defp load(socket) do
    scope = socket.assigns.current_scope

    if Authorization.can?(scope, :view_library) do
      {:ok, overview} = Library.overview(scope)
      {:ok, catalogue} = Catalogue.stats(scope)
      {:ok, recent_releases} = Catalogue.recent_releases(scope, 6)
      {:ok, roots} = Library.list_storage_roots(scope)
      {:ok, scans} = Library.latest_scans(scope)
      latest = Enum.map(roots, &{&1, scans[&1.id]})
      problems = latest |> Enum.map(fn {_root, scan} -> (scan && scan.problems_found) || 0 end)

      assign(socket,
        tagging: Cantella.Tagging.attention(),
        renames: Cantella.Renaming.attention(),
        discogs: Cantella.Discogs.attention(scope),
        musicbrainz: Cantella.MusicBrainz.attention(scope),
        acoustid: Cantella.AcoustID.attention(scope),
        suggestions: Cantella.Suggestions.attention(scope),
        artwork: Cantella.Artwork.attention(scope),
        copies: Cantella.Conversion.Upkeep.out_of_date_count(),
        rips: Cantella.RipLogs.attention(),
        replaygain: Cantella.ReplayGain.attention(),
        grouping:
          if(Authorization.can?(scope, :edit_library),
            do: Cantella.Catalogue.Grouping.disagreements(),
            else: []
          ),
        downloads: if(Cantella.Acquisition.configured?(), do: Cantella.Acquisition.counts()),
        waiting_downloads: Cantella.Acquisition.waiting(),
        upgrades: Cantella.Acquisition.Upgrades.notices(),
        recycle_waiting: Cantella.Library.RecycleBin.waiting(),
        overview: overview,
        catalogue: catalogue,
        recent_releases: recent_releases,
        latest_scans: latest,
        scan_problems: Enum.sum(problems)
      )
    else
      assign(socket,
        overview: nil,
        downloads: nil,
        waiting_downloads: [],
        upgrades: [],
        recycle_waiting: [],
        latest_scans: [],
        scan_problems: 0,
        grouping: [],
        suggestions: %{values: [], grouping: []},
        artwork: %{count: 0, examples: []},
        replaygain: %{missing: [], outdated: []},
        rips: %{
          count: 0,
          examples: [],
          mismatches: 0,
          mismatch_examples: [],
          disagreements: 0,
          disagreement_examples: []
        }
      )
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Overview
        <:subtitle>Your music, at a glance</:subtitle>
      </.header>

      <div :if={@overview} class="grid grid-cols-1 gap-4 sm:grid-cols-2 lg:grid-cols-12">
        <.stat id="stat-tracks" icon="hero-musical-note" label="Tracks">
          {Format.count(@catalogue.tracks)}
        </.stat>
        <.stat id="stat-releases" icon="hero-rectangle-stack" label="Releases">
          {Format.count(@catalogue.releases)}
        </.stat>
        <.stat id="stat-artists" icon="hero-user-group" label="Artists">
          {Format.count(@catalogue.artists)}
        </.stat>
        <.stat id="stat-storage" icon="hero-circle-stack" label="Storage used">
          {Format.size(@overview.size)}
        </.stat>

        <.panel id="needs-attention" title="Needs attention">
          <:badge :if={attention_total(assigns) > 0}>
            <span class="rounded-full bg-warning/15 px-2 py-0.5 text-xs font-medium text-warning">
              {ngettext("1 item", "%{count} items", attention_total(assigns))}
            </span>
          </:badge>
          <p :if={attention_total(assigns) == 0} class="text-sm text-base-content/60">
            Nothing needs your attention.
          </p>
          <ul class="divide-y divide-base-300">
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
              detail="Lossy files in a Lossless library, or lossless ones in a Lossy one. Nothing is moved."
              navigate={~p"/library/files?filter=misplaced"}
              files={@overview.examples.misplaced}
            />
            <.attention
              :if={@tagging.conflicts.count > 0}
              id="attention-tag-conflicts"
              icon="hero-exclamation-circle"
              count={@tagging.conflicts.count}
              title="Tag conflicts"
              detail="Changed outside Cantella while a tag change was waiting. Choose which to keep."
              navigate={false}
              files={@tagging.conflicts.examples}
            />
            <.attention
              :if={@tagging.ready.count > 0}
              id="attention-ready-to-write"
              icon="hero-pencil-square"
              count={@tagging.ready.count}
              title="Ready to write"
              detail="These files can take their waiting tag changes now. Write or discard them."
              navigate={false}
              files={@tagging.ready.examples}
            />
            <.attention
              :if={@tagging.unwritten.count > 0}
              id="attention-unwritten"
              icon="hero-pencil-square"
              count={@tagging.unwritten.count}
              title="Unsaved tag changes"
              detail="Edits Cantella couldn't write to these files yet. The catalogue shows them; the files don't."
              navigate={false}
              files={@tagging.unwritten.examples}
            />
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
            <.attention
              :if={@discogs.candidates.count > 0}
              id="attention-discogs-candidates"
              icon="hero-user-group"
              count={@discogs.candidates.count}
              title="Artists to link to Discogs"
              detail={"Candidates wait for you to choose: #{names(@discogs.candidates)}."}
              navigate={~p"/artists/discogs"}
            />
            <.attention
              :if={@discogs.editions.count > 0}
              id="attention-discogs-editions"
              icon="hero-queue-list"
              count={@discogs.editions.count}
              title="Editions to find on Discogs"
              detail={"Cantella wasn't sure which Discogs release these are: #{Enum.map_join(@discogs.editions.examples, ", ", & &1.title)}."}
              navigate={~p"/releases/discogs"}
            />
            <.attention
              :if={@musicbrainz.editions.count > 0}
              id="attention-musicbrainz-editions"
              icon="hero-queue-list"
              count={@musicbrainz.editions.count}
              title="Editions to find on MusicBrainz"
              detail={"Cantella wasn't sure which MusicBrainz release these are: #{Enum.map_join(@musicbrainz.editions.examples, ", ", & &1.title)}."}
              navigate={~p"/releases/musicbrainz"}
            />
            <.attention
              :if={@suggestions.values != [] or @suggestions.grouping != []}
              id="attention-suggested-values"
              icon="hero-light-bulb"
              count={length(@suggestions.values) + length(@suggestions.grouping)}
              title="Suggested values"
              detail={suggestions_detail(@suggestions)}
              navigate={~p"/releases/suggestions"}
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
            <.attention
              :if={@discogs.conflicts.count > 0}
              id="attention-discogs-conflicts"
              icon="hero-link"
              count={@discogs.conflicts.count}
              title="Discogs link conflicts"
              detail="Tags name a different Discogs entry from the one linked."
              navigate={subject_path(hd(@discogs.conflicts.examples))}
            />
            <.attention
              :if={@musicbrainz.conflicts.count > 0}
              id="attention-musicbrainz-conflicts"
              icon="hero-link"
              count={@musicbrainz.conflicts.count}
              title="MusicBrainz link conflicts"
              detail="Tags name a different MusicBrainz release from the one linked."
              navigate={subject_path(hd(@musicbrainz.conflicts.examples))}
            />
            <.attention
              :if={@grouping != []}
              id="attention-grouping"
              icon="hero-square-2-stack"
              count={length(@grouping)}
              title="Editions to sort out"
              detail={"Tags and choices disagree about which albums these are: #{grouping_titles(@grouping)}."}
              navigate={~p"/releases/#{elem(hd(@grouping).releases, 0).id}"}
            />
            <.attention
              :if={@discogs.failing}
              id="attention-discogs-failing"
              icon="hero-signal-slash"
              count={1}
              title="Discogs connection failing"
              detail="Discogs refused the token or hasn't answered for over an hour."
              navigate={~p"/settings/integrations"}
            />
            <.attention
              :if={@musicbrainz.failing}
              id="attention-musicbrainz-failing"
              icon="hero-signal-slash"
              count={1}
              title="MusicBrainz connection failing"
              detail="MusicBrainz hasn't answered for over an hour."
              navigate={~p"/settings/integrations"}
            />
            <.attention
              :if={@acoustid.failing}
              id="attention-acoustid-failing"
              icon="hero-signal-slash"
              count={1}
              title="AcoustID connection failing"
              detail="AcoustID refused the key or hasn't answered for over an hour."
              navigate={~p"/settings/integrations"}
            />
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
          </ul>
        </.panel>

        <.panel id="library-activity" title="Library activity">
          <p :if={@latest_scans == []} class="text-sm text-base-content/60">
            No Storage Roots yet.
            <.link
              :if={Authorization.can?(@current_scope, :manage_storage_roots)}
              navigate={~p"/settings/storage-roots"}
              class="link"
            >
              Add one
            </.link>
            to start.
          </p>
          <ul class="divide-y divide-base-300">
            <li
              :for={{root, scan} <- @latest_scans}
              id={"latest-scan-#{root.id}"}
              data-status={scan && scan.status}
              class="flex items-center gap-3 py-2.5"
            >
              <.scan_icon scan={scan} />
              <div class="min-w-0">
                <p class="font-medium">{root.name}</p>
                <p class="text-xs text-base-content/60">{scan_summary(scan)}</p>
              </div>
            </li>
          </ul>
        </.panel>

        <.panel :if={@downloads} id="downloads" title="Downloads">
          <:badge>
            <.link navigate={~p"/downloads"} class="text-sm text-base-content/60 hover:underline">
              Queue →
            </.link>
          </:badge>
          <dl class="space-y-3 text-sm">
            <div
              :for={
                {key, label, statuses} <- [
                  {"downloading", "Downloading", [:queued, :downloading, :paused]},
                  {"importing", "Being imported", [:completed, :checking, :importing]},
                  {"waiting", "Waiting for you", [:waiting]},
                  {"imported", "Imported", [:imported]},
                  {"failed", "Failed", [:failed]}
                ]
              }
              id={"downloads-#{key}"}
              class="flex items-center justify-between"
            >
              <dt class="text-base-content/70">{label}</dt>
              <dd class={[
                "tabular-nums",
                (key == "failed" and count(@downloads, statuses) > 0) && "text-error"
              ]}>
                {count(@downloads, statuses)}
              </dd>
            </div>
          </dl>
        </.panel>

        <.panel id="library-health" title="Library health">
          <dl class="space-y-3 text-sm">
            <div id="health-audio-files" class="flex items-center justify-between">
              <dt class="text-base-content/70">Audio Files</dt>
              <dd class="tabular-nums">
                {Format.count(@overview.audio_files)} in {ngettext(
                  "1 Storage Root",
                  "%{count} Storage Roots",
                  @overview.storage_roots
                )}
              </dd>
            </div>
            <div id="health-playing-time" class="flex items-center justify-between">
              <dt class="text-base-content/70">Playing time</dt>
              <dd class="tabular-nums">{Format.playing_time(@overview.duration_ms)}</dd>
            </div>
            <div class="flex items-center justify-between">
              <dt class="text-base-content/70">Embedded artwork</dt>
              <dd class="tabular-nums">
                {@overview.with_artwork} of {Format.count(@overview.audio_files)}
                <span class="text-base-content/50">
                  ({percent(@overview.with_artwork, @overview.audio_files)})
                </span>
              </dd>
            </div>
            <div :if={@overview.formats != []}>
              <dt class="mb-1.5 text-base-content/70">Formats</dt>
              <dd class="flex h-2 overflow-hidden rounded-full bg-base-300">
                <span
                  :for={{{format, count}, i} <- Enum.with_index(@overview.formats)}
                  class={["h-full", format_color(i)]}
                  style={"width: #{count / @overview.audio_files * 100}%"}
                />
              </dd>
              <dd class="mt-2 flex flex-wrap gap-x-4 gap-y-1 text-xs text-base-content/70">
                <span
                  :for={{{format, count}, i} <- Enum.with_index(@overview.formats)}
                  class="flex items-center gap-1.5"
                >
                  <span class={["size-2 rounded-full", format_color(i)]} />
                  {Format.format(format)} <span class="tabular-nums">{count}</span>
                </span>
              </dd>
            </div>
          </dl>
        </.panel>

        <section
          id="recently-added"
          class="rounded-box border border-base-300 bg-base-100 p-4 lg:col-span-12"
        >
          <div class="mb-3 flex items-center justify-between">
            <h2 class="font-semibold">Recently added</h2>
            <.link navigate={~p"/releases"} class="text-sm text-base-content/60 hover:underline">
              All Releases →
            </.link>
          </div>
          <p :if={@recent_releases == []} class="text-sm text-base-content/60">Nothing yet.</p>
          <.cover_grid id="recent-releases">
            <.release_card :for={release <- @recent_releases} release={release} />
          </.cover_grid>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp count(counts, statuses), do: statuses |> Enum.map(&Map.get(counts, &1, 0)) |> Enum.sum()

  attr :id, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  defp stat(assigns) do
    ~H"""
    <div id={@id} class="rounded-box border border-base-300 bg-base-100 p-4 lg:col-span-3">
      <.icon name={@icon} class="size-5 text-base-content/60" />
      <p class="mt-2 text-2xl font-semibold tabular-nums">{render_slot(@inner_block)}</p>
      <p class="text-sm text-base-content/60">{@label}</p>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  slot :badge
  slot :inner_block, required: true

  defp panel(assigns) do
    ~H"""
    <section id={@id} class="rounded-box border border-base-300 bg-base-100 p-4 lg:col-span-6">
      <div class="mb-3 flex items-center justify-between gap-2">
        <h2 class="font-semibold">{@title}</h2>
        {render_slot(@badge)}
      </div>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :id, :string, required: true
  attr :icon, :string, required: true
  attr :count, :integer, required: true
  attr :title, :string, required: true
  attr :detail, :string, required: true
  attr :navigate, :any, required: true, doc: "where to see them all, or false"
  attr :files, :list, default: [], doc: "a few of the Audio Files, linked directly"

  defp attention(assigns) do
    ~H"""
    <li id={@id} class="py-2.5">
      <.link :if={@navigate} navigate={@navigate} class="group flex items-center gap-3">
        <.attention_row {assigns} />
      </.link>
      <div :if={!@navigate} class="flex items-center gap-3">
        <.attention_row {assigns} />
      </div>
      <ul :if={@files != []} class="mt-1.5 ml-8 space-y-0.5 text-xs">
        <li :for={file <- @files}>
          <.link
            navigate={~p"/library/files/#{file.id}"}
            id={"#{@id}-file-#{file.id}"}
            class="block truncate text-base-content/70 hover:text-base-content hover:underline"
            title={"#{file.storage_root.name}: #{file.relative_path}"}
          >
            {file.relative_path}
          </.link>
        </li>
        <li :if={@count > length(@files)} class="text-base-content/50">
          and {@count - length(@files)} more
        </li>
      </ul>
    </li>
    """
  end

  defp attention_row(assigns) do
    ~H"""
    <.icon name={@icon} class="size-5 shrink-0 text-warning" />
    <div class="min-w-0">
      <p class="font-medium group-hover:underline">{@title}</p>
      <p class="text-xs text-base-content/60">{@detail}</p>
    </div>
    <span class="ml-auto text-lg font-semibold tabular-nums">{@count}</span>
    """
  end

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

  defp scan_summary(nil), do: "Never scanned"
  defp scan_summary(%{status: :queued}), do: "Scan queued"
  defp scan_summary(%{status: :running}), do: "Scanning…"
  defp scan_summary(%{status: :failed, error: error}), do: "Last Scan failed: #{error}"

  defp scan_summary(%{status: :completed} = scan) do
    files = ngettext("1 Audio File", "%{count} Audio Files", scan.files_seen)
    "Scanned #{Format.datetime(scan.finished_at)} · #{files}"
  end

  defp attention_total(assigns) do
    o = assigns.overview

    t = assigns.tagging
    d = assigns.discogs
    mb = assigns.musicbrainz

    o.missing + o.unreadable + o.no_snapshot + o.audio_changed + o.possible_moves + o.duplicates +
      o.misplaced +
      t.unwritten.count + t.ready.count + t.conflicts.count + assigns.renames.count +
      assigns.scan_problems + d.candidates.count + d.editions.count + d.conflicts.count +
      length(assigns.grouping) + length(assigns.suggestions.values) +
      length(assigns.suggestions.grouping) + if(d.failing, do: 1, else: 0) +
      mb.editions.count + mb.conflicts.count + if(mb.failing, do: 1, else: 0) +
      if(assigns.acoustid.failing, do: 1, else: 0) + assigns.artwork.count + assigns.copies +
      assigns.rips.count + assigns.rips.mismatches +
      assigns.rips.disagreements + length(assigns.replaygain.missing) +
      length(assigns.replaygain.outdated) + length(assigns.waiting_downloads) +
      length(assigns.upgrades) + length(assigns.recycle_waiting)
  end

  defp suggestions_detail(%{values: values, grouping: grouping}) do
    [
      values != [] &&
        "Details to add or check for #{Enum.map_join(Enum.take(values, 3), ", ", & &1.release.title)}",
      grouping != [] && ngettext("1 pair to group", "%{count} pairs to group", length(grouping))
    ]
    |> Enum.filter(& &1)
    |> Enum.join("; ")
    |> Kernel.<>(".")
  end

  defp grouping_titles(disagreements) do
    disagreements
    |> Enum.flat_map(fn %{releases: {a, b}} -> [a.title, b.title] end)
    |> Enum.uniq()
    |> Enum.take(4)
    |> Enum.join(", ")
  end

  defp names(%{count: count, examples: examples}) do
    names = Enum.map_join(examples, ", ", & &1.name)
    if count > length(examples), do: "#{names} and #{count - length(examples)} more", else: names
  end

  defp subject_path(%{subject_type: "artist", subject_id: id}), do: ~p"/artists/#{id}"
  defp subject_path(%{subject_type: "release", subject_id: id}), do: ~p"/releases/#{id}"

  defp percent(_part, 0), do: "0%"
  defp percent(part, whole), do: "#{round(part / whole * 100)}%"

  defp format_color(0), do: "bg-primary"
  defp format_color(1), do: "bg-accent"
  defp format_color(_), do: "bg-success"
end
