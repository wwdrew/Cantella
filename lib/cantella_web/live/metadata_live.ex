defmodule CantellaWeb.MetadataLive do
  @moduledoc """
  Metadata (#150): everything about your tags and catalogue values in one
  place. Review gathers the metadata queues from Needs attention, each
  linking to the page that works through it.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.AttentionComponents

  alias Cantella.{Activity, Authorization}
  alias Cantella.Catalogue.{Completeness, Grouping, Uncatalogued}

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
     |> load()
     |> assign_async(:hinted, fn ->
       {:ok, hinted} = Uncatalogued.hinted(scope)
       {:ok, %{hinted: hinted}}
     end)
     |> assign_async(:completeness, fn ->
       {:ok, report} = Completeness.report(scope)
       {:ok, %{completeness: report}}
     end)}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope

    assign(socket,
      tagging: Cantella.Tagging.attention(),
      locked: Cantella.Tagging.Locks.attention(),
      discogs: Cantella.Discogs.attention(scope),
      musicbrainz: Cantella.MusicBrainz.attention(scope),
      acoustid: Cantella.AcoustID.attention(scope),
      suggestions: Cantella.Suggestions.attention(scope),
      grouping:
        if(Authorization.can?(scope, :edit_library), do: Grouping.disagreements(), else: [])
    )
  end

  @impl true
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
      <.header eyebrow="Manage" icon="hero-tag">
        Metadata
        <:subtitle>Your tags and catalogue values: what's waiting for you to check.</:subtitle>
      </.header>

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

      <section id="metadata-review" class="space-y-4">
        <h2 class="text-lg font-semibold">Review</h2>

        <p
          :if={!@from_sources and !@your_tags and hinted(@hinted) == 0}
          id="nothing-to-review"
          class="text-sm text-muted"
        >
          Nothing to review.
        </p>

        <div
          :if={@from_sources or hinted(@hinted) > 0}
          id="review-from-sources"
          class="rounded-box border border-base-300 bg-base-100 p-4"
        >
          <h3 class="mb-1 font-semibold">From sources</h3>
          <ul class="divide-y divide-base-200">
            <.fill_empty gaps={Cantella.Suggestions.gaps(@suggestions.values)} />
            <.suggested_values suggestions={@suggestions} />
            <.discogs_editions discogs={@discogs} />
            <.musicbrainz_editions musicbrainz={@musicbrainz} />
            <.grouping grouping={@grouping} />
            <.discogs_candidates discogs={@discogs} />
            <.acoustid_doubtful acoustid={@acoustid} />
            <.discogs_conflicts discogs={@discogs} />
            <.musicbrainz_conflicts musicbrainz={@musicbrainz} />
            <.uncatalogued_hints :if={hinted(@hinted) > 0} hinted={@hinted.result} />
          </ul>
        </div>

        <div
          :if={@your_tags}
          id="review-your-tags"
          class="rounded-box border border-base-300 bg-base-100 p-4"
        >
          <h3 class="mb-1 font-semibold">Your tags</h3>
          <ul class="divide-y divide-base-200">
            <.tag_conflicts tagging={@tagging} />
            <.ready_to_write tagging={@tagging} />
            <.unwritten tagging={@tagging} />
            <.locked_changed locked={@locked} />
          </ul>
        </div>
      </section>

      <section id="metadata-completeness" class="space-y-2">
        <h2 class="text-lg font-semibold">Completeness</h2>
        <p class="text-sm text-muted">
          Releases lacking each field, or whose files hold it differently. From your files' tags.
        </p>
        <.async_result :let={report} assign={@completeness}>
          <:loading>
            <p class="text-sm text-muted">Counting…</p>
          </:loading>
          <:failed>
            <p class="text-sm text-error">Couldn't count them.</p>
          </:failed>
          <p :if={report.releases == 0} class="text-sm text-muted">No Releases yet.</p>
          <div
            :for={{group, fields} <- Enum.group_by(report.fields, & &1.group) |> in_order()}
            :if={report.releases > 0}
            id={"completeness-group-#{group}"}
            class="rounded-box border border-base-300 bg-base-100 p-4"
          >
            <h3 class="mb-1 font-semibold">{group_name(group)}</h3>
            <p :if={group in [:edition, :link]} class="mb-1 text-xs text-muted">
              Uncatalogued Releases aren't counted.
            </p>
            <table class="w-full text-sm">
              <tbody class="divide-y divide-base-200">
                <tr :for={row <- fields} id={"completeness-#{row.field}"}>
                  <td class="py-1.5 capitalize">{field_name(row.field)}</td>
                  <td class="py-1.5 text-right tabular-nums">
                    <.link
                      :if={MapSet.size(row.missing) > 0}
                      id={"completeness-#{row.field}-missing"}
                      navigate={~p"/releases?#{[missing: row.field]}"}
                      class="link"
                    >
                      {MapSet.size(row.missing)} missing
                    </.link>
                    <span :if={MapSet.size(row.missing) > 0} class="text-xs text-muted">
                      · {percent(MapSet.size(row.missing), row.of)}
                    </span>
                    <span :if={MapSet.size(row.missing) == 0} class="text-success">
                      <.icon name="hero-check" class="size-4" /> all
                    </span>
                  </td>
                  <td class="w-40 py-1.5 text-right tabular-nums">
                    <.link
                      :if={row.mixed && MapSet.size(row.mixed) > 0}
                      id={"completeness-#{row.field}-mixed"}
                      navigate={~p"/releases?#{[mixed: row.field]}"}
                      class="link"
                    >
                      {MapSet.size(row.mixed)} mixed
                    </.link>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </.async_result>
      </section>
    </Layouts.app>
    """
  end

  defp from_sources(assigns) do
    %{discogs: d, musicbrainz: mb, acoustid: a, suggestions: s, grouping: g} = assigns

    d.candidates.count + d.editions.count + d.conflicts.count + mb.editions.count +
      mb.conflicts.count + a.doubtful.count + length(s.values) + length(s.grouping) + length(g) >
      0
  end

  defp your_tags(%{tagging: t, locked: locked}),
    do: t.conflicts.count + t.ready.count + t.unwritten.count + locked.count > 0

  defp in_order(groups), do: for({group, _} <- Completeness.groups(), do: {group, groups[group]})

  defp group_name(:release), do: "Release"
  defp group_name(:edition), do: "Edition details"
  defp group_name(:track), do: "Tracks"
  defp group_name(:link), do: "Links"

  defp field_name(:musicbrainz), do: "MusicBrainz release"
  defp field_name(:discogs), do: "Discogs release"
  defp field_name(field), do: Cantella.Tagging.label(field)

  defp percent(_part, 0), do: "0%"
  defp percent(part, whole), do: "#{round(part * 100 / whole)}%"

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
