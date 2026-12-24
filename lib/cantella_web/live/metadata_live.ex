defmodule CantellaWeb.MetadataLive do
  @moduledoc """
  Metadata (#150): everything about your tags and catalogue values in one
  place. Review gathers the metadata queues from Needs attention, each
  linking to the page that works through it.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents
  import CantellaWeb.WorklistComponents

  import CantellaWeb.AttentionComponents

  import CantellaWeb.Recall

  alias Cantella.{Activity, Authorization}
  alias Cantella.Catalogue.{Completeness, Grouping, Health, Uncatalogued}

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  # Job events can come many times a second; the counts reload at most this often.
  @reload_ms 1_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Activity.subscribe()
      Cantella.Discogs.subscribe()
      Cantella.MusicBrainz.subscribe()
      Cantella.AcoustID.subscribe()
      Grouping.subscribe()
    end

    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(page_title: "Metadata", reload?: false)
     |> load(&recall_page/4)
     |> assign_async(:hinted, fn ->
       {:ok, hinted} = Uncatalogued.hinted(scope)
       {:ok, %{hinted: hinted}}
     end)
     |> assign_async(:health, fn ->
       {:ok, health} = Health.report(scope)
       {:ok, %{health: health}}
     end)
     |> assign_async(:completeness, fn ->
       {:ok, report} = Completeness.report(scope)
       {:ok, %{completeness: report}}
     end)}
  end

  # `fill` is `recall_page/4` as the page opens and `recompute_page/4` after.
  defp load(socket, fill \\ &recompute_page/4) do
    scope = socket.assigns.current_scope
    fill.(socket, {:metadata, scope.user.id}, fn -> counts(scope) end, &assign/2)
  end

  defp counts(scope) do
    can_edit = Authorization.can?(scope, :edit_library)

    %{
      tagging: Cantella.Tagging.attention(),
      locked: Cantella.Tagging.Locks.attention(),
      discogs: Cantella.Discogs.attention(scope),
      musicbrainz: Cantella.MusicBrainz.attention(scope),
      acoustid: Cantella.AcoustID.attention(scope),
      suggestions: Cantella.Suggestions.attention(scope),
      grouping: if(can_edit, do: Grouping.disagreements(), else: []),
      duplicates: if(can_edit, do: Cantella.Catalogue.ArtistMerge.attention(), else: [])
    }
  end

  @impl true
  def handle_async(:recall_page, {:ok, value}, socket),
    do: {:noreply, refreshed_page(socket, value, &assign/2)}

  def handle_async(:recall_page, {:exit, _}, socket), do: {:noreply, socket}

  @impl true
  def render(%{ready?: false} = assigns) do
    ~H"""
    <.loading_page flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]} />
    """
  end

  def render(assigns) do
    assigns =
      assign(assigns,
        from_sources: from_sources(assigns),
        your_tags: your_tags(assigns),
        failing:
          assigns.discogs.failing or assigns.musicbrainz.failing or assigns.acoustid.failing
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:overview} />
      <.header eyebrow="Manage" icon="hero-tag">Metadata</.header>

      <.help_panel
        id="metadata-help"
        steps={[
          "Under \"To review\", each line is a job waiting for you, with how many items it has.",
          "Click a line, or its tab above, to work through that list.",
          "Every list works the same way: open an artist, look at each release, press the button that fits."
        ]}
        note="Nothing changes until you press a button on one of those lists."
      >
        Metadata is the information about your music: titles, years, covers, and which Discogs or
        MusicBrainz entry each release is. This page is the starting point. It shows what Cantella
        thinks needs a look and how healthy your library is.
      </.help_panel>

      <div class="space-y-4">
        <div :if={@failing} id="metadata-connections" role="alert" class="alert alert-warning">
          <.icon name="hero-signal-slash" class="size-5" />
          <div class="min-w-0 flex-1">
            <p class="font-medium">A connection is failing, so these counts may stall.</p>
            <ul class="text-sm">
              <.discogs_failing discogs={@discogs} />
              <.musicbrainz_failing musicbrainz={@musicbrainz} />
              <.acoustid_failing acoustid={@acoustid} />
            </ul>
          </div>
        </div>

        <.panel id="metadata-review" title="To review" class="space-y-1">
          <.empty :if={!@from_sources and !@your_tags and hinted(@hinted) == 0} id="nothing-to-review">
            Nothing to review.
          </.empty>

          <ul
            :if={@from_sources or hinted(@hinted) > 0}
            id="review-from-sources"
            class="flex flex-col"
          >
            <.fill_empty gaps={Cantella.Suggestions.gaps(@suggestions.values)} />
            <.suggested_values suggestions={@suggestions} />
            <.discogs_editions discogs={@discogs} />
            <.musicbrainz_editions musicbrainz={@musicbrainz} />
            <.grouping grouping={@grouping} />
            <.duplicate_artists duplicates={@duplicates} />
            <.discogs_candidates discogs={@discogs} />
            <.acoustid_doubtful acoustid={@acoustid} />
            <.discogs_conflicts discogs={@discogs} />
            <.musicbrainz_conflicts musicbrainz={@musicbrainz} />
            <.uncatalogued_hints :if={hinted(@hinted) > 0} hinted={@hinted.result} />
          </ul>

          <ul
            :if={@your_tags}
            id="review-your-tags"
            class={[
              "flex flex-col",
              (@from_sources or hinted(@hinted) > 0) && "border-t border-base-200"
            ]}
          >
            <.tag_conflicts tagging={@tagging} />
            <.ready_to_write tagging={@tagging} />
            <.unwritten tagging={@tagging} />
            <.locked_changed locked={@locked} />
          </ul>
        </.panel>

        <.panel id="metadata-health" title="Library health" class="space-y-3">
          <:actions>
            <span
              class="text-faint"
              title="Each Release passes or fails the checks that apply to it; its score is the share it passes, and the library's is the average. Nothing here is written to your files."
            >
              <.icon name="hero-information-circle" class="size-4" />
            </span>
          </:actions>
          <.async_result :let={health} assign={@health}>
            <:loading>
              <.empty id="health-loading">Checking…</.empty>
            </:loading>
            <:failed>
              <p class="text-sm text-error">Couldn't check them.</p>
            </:failed>
            <.empty :if={health.releases == 0} id="health-none">No Releases yet.</.empty>
            <.health :if={health.releases > 0} health={health} />
          </.async_result>
        </.panel>

        <.panel id="metadata-completeness" title="Completeness" class="space-y-3">
          <:actions>
            <span
              class="text-faint"
              title="Releases lacking each field, or whose files hold it differently, from your files' tags. Edition details and Links leave out uncatalogued Releases."
            >
              <.icon name="hero-information-circle" class="size-4" />
            </span>
          </:actions>
          <.async_result :let={report} assign={@completeness}>
            <:loading>
              <.empty id="completeness-loading">Counting…</.empty>
            </:loading>
            <:failed>
              <p class="text-sm text-error">Couldn't count them.</p>
            </:failed>
            <.empty :if={report.releases == 0} id="completeness-none">No Releases yet.</.empty>
            <.completeness :if={report.releases > 0} report={report} />
          </.async_result>
        </.panel>
      </div>
    </Layouts.app>
    """
  end

  attr :health, :map, required: true

  defp health(assigns) do
    ~H"""
    <div class="flex flex-wrap items-center gap-x-8 gap-y-3">
      <div id="health-score" class="text-center">
        <div class="text-4xl font-semibold tabular-nums">{@health.score}</div>
        <div class="text-xs uppercase tracking-wider text-muted">out of 100</div>
      </div>
      <div class="min-w-64 flex-1">
        <div
          :for={row <- @health.checks}
          id={"health-#{row.check}"}
          class="flex items-center gap-3 py-1 text-sm"
        >
          <span class="w-48 shrink-0 truncate">{check_name(row.check)}</span>
          <span class="w-24 shrink-0 text-right text-xs tabular-nums text-muted">
            {share(MapSet.size(row.applies) - MapSet.size(row.failing), MapSet.size(row.applies))}%
          </span>
          <.link
            :if={MapSet.size(row.failing) > 0}
            id={"health-#{row.check}-failing"}
            navigate={~p"/releases?#{[check: row.check]}"}
            class="link tabular-nums"
          >
            {MapSet.size(row.failing)} to fix
          </.link>
          <span :if={MapSet.size(row.failing) == 0} class="text-xs text-success">
            <.icon name="hero-check" class="size-4" /> All good
          </span>
        </div>
      </div>
    </div>
    <.link
      :if={Enum.any?(@health.checks, &(MapSet.size(&1.failing) > 0))}
      id="health-any"
      navigate={~p"/releases?#{[check: "any"]}"}
      class="link text-sm"
    >
      Show every Release with something to fix
    </.link>
    """
  end

  defp check_name("tags"), do: "Tags complete"
  defp check_name("links"), do: "Linked to MusicBrainz and Discogs"
  defp check_name("artwork"), do: "Artwork without problems"
  defp check_name("replaygain"), do: "ReplayGain current"
  defp check_name("rips"), do: "Files match their rip log"
  defp check_name("matches"), do: "Links that look right"

  attr :report, :map, required: true

  defp completeness(assigns) do
    by_group = Enum.group_by(assigns.report.fields, & &1.group)

    {open, done} =
      Enum.reduce(Completeness.groups(), {[], []}, fn {group, _}, {open, done} ->
        {complete, rest} = Enum.split_with(by_group[group] || [], &complete?/1)
        {if(rest == [], do: open, else: open ++ [{group, rest}]), done ++ complete}
      end)

    assigns = assign(assigns, open: open, done: done)

    ~H"""
    <div class="gap-x-8 md:columns-2">
      <div
        :for={{group, rows} <- @open}
        id={"completeness-group-#{group}"}
        class="mb-4 break-inside-avoid"
      >
        <h3 class="mb-1 text-xs font-semibold uppercase tracking-wider text-muted">
          {group_name(group)}
        </h3>
        <.completeness_row :for={row <- rows} row={row} />
      </div>
    </div>
    <p :if={@done != []} id="completeness-complete" class="text-sm text-muted">
      <.icon name="hero-check" class="size-4 text-success" />
      Complete: {Enum.map_join(@done, ", ", &field_name(&1.field))}
    </p>
    """
  end

  attr :row, :map, required: true

  defp completeness_row(assigns) do
    %{row: %{of: of, missing: missing}} = assigns
    missing = MapSet.size(missing)
    assigns = assign(assigns, missing: missing, share: share(of - missing, of))

    ~H"""
    <div id={"completeness-#{@row.field}"} class="flex items-center gap-3 py-1.5 text-sm">
      <span class="w-40 shrink-0 truncate capitalize">{field_name(@row.field)}</span>
      <div
        role="meter"
        aria-valuemin="0"
        aria-valuemax="100"
        aria-valuenow={@share}
        class="h-1.5 min-w-8 flex-1 overflow-hidden rounded-full bg-base-300"
      >
        <div
          class="h-full rounded-full"
          style={"width: #{@share}%; background: var(--color-lossless)"}
        />
      </div>
      <span class="w-10 shrink-0 text-right text-xs tabular-nums text-muted">{@share}%</span>
      <span class="w-20 shrink-0 text-right tabular-nums">
        <.link
          :if={@missing > 0}
          id={"completeness-#{@row.field}-missing"}
          navigate={~p"/releases?#{[missing: @row.field]}"}
          class="link"
        >
          {@missing} missing
        </.link>
      </span>
      <span class="w-16 shrink-0 text-right tabular-nums">
        <.link
          :if={@row.mixed && MapSet.size(@row.mixed) > 0}
          id={"completeness-#{@row.field}-mixed"}
          navigate={~p"/releases?#{[mixed: @row.field]}"}
          class="badge badge-warning badge-soft badge-sm"
        >
          {MapSet.size(@row.mixed)} mixed
        </.link>
      </span>
    </div>
    """
  end

  defp complete?(%{missing: missing, mixed: mixed}),
    do: MapSet.size(missing) == 0 and (is_nil(mixed) or MapSet.size(mixed) == 0)

  defp share(_part, 0), do: 100
  defp share(part, whole), do: round(part * 100 / whole)

  defp from_sources(assigns) do
    %{discogs: d, musicbrainz: mb, acoustid: a, suggestions: s, grouping: g, duplicates: dup} =
      assigns

    d.candidates.count + d.editions.count + d.conflicts.count + mb.editions.count +
      mb.conflicts.count + a.doubtful.count + length(s.values) + length(s.grouping) + length(g) +
      length(dup) >
      0
  end

  defp your_tags(%{tagging: t, locked: locked}),
    do: t.conflicts.count + t.ready.count + t.unwritten.count + locked.count > 0

  defp group_name(:release), do: "Release"
  defp group_name(:edition), do: "Edition details"
  defp group_name(:track), do: "Tracks"
  defp group_name(:link), do: "Links"

  defp field_name(:musicbrainz), do: "MusicBrainz release"
  defp field_name(:discogs), do: "Discogs release"
  defp field_name(field), do: Cantella.Tagging.label(field)

  defp hinted(%{ok?: true, result: %{count: count}}), do: count
  defp hinted(_async), do: 0

  @impl true
  def handle_info(:reload, socket), do: {:noreply, socket |> assign(:reload?, false) |> load()}

  def handle_info(_changed, %{assigns: %{reload?: true}} = socket), do: {:noreply, socket}

  def handle_info(_changed, socket) do
    Process.send_after(self(), :reload, @reload_ms)
    {:noreply, assign(socket, :reload?, true)}
  end
end
