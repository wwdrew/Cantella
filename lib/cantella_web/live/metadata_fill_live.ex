defmodule CantellaWeb.MetadataFillLive do
  @moduledoc """
  Accepting Suggested values in bulk, by kind of tag (#150). Empty tags come
  first: tick the kinds and they're written to every album that lacks them.
  Tags that differ from a source are looked at one kind at a time, nothing
  ticked, since writing those replaces the User's own value. Either way it
  runs in the background and a whole run can be undone.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents

  import CantellaWeb.Recall

  alias Cantella.{Suggestions, Tagging}

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  # How often a run's progress is read again while it's going.
  @tick 3_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Cantella.Activity.subscribe()

    {:ok,
     socket
     |> assign(page_title: "Fill gaps", artist: nil, open: nil, ticking: false)
     |> load(&recall_page/4)
     |> load_runs()}
  end

  # `fill` is `recall_page/4` as the page opens and `recompute_page/4` after.
  defp load(socket, fill \\ &recompute_page/4) do
    scope = socket.assigns.current_scope
    fill.(socket, {:waiting, scope.user.id}, fn -> waiting(scope) end, &show_waiting/2)
  end

  defp waiting(scope) do
    {:ok, waiting} = Suggestions.waiting(scope)
    waiting
  end

  defp show_waiting(socket, waiting) do
    socket
    |> assign(
      gaps: Suggestions.gaps(waiting, [:gap]),
      differs: Suggestions.gaps(waiting, [:differs])
    )
    |> choose_all()
  end

  # Every kind of empty tag starts ticked.
  defp choose_all(socket) do
    fields = socket.assigns |> shown(:gaps) |> Enum.flat_map(& &1.gaps) |> Enum.map(& &1.field)

    assign(socket, chosen: MapSet.new(fields, &to_string/1), picked: MapSet.new())
  end

  defp load_runs(socket) do
    runs = Suggestions.fill_runs()
    busy? = Enum.any?(runs, &busy?/1)

    if busy? and connected?(socket) and not socket.assigns.ticking,
      do: Process.send_after(self(), :tick, @tick)

    assign(socket, runs: runs, ticking: busy?)
  end

  defp busy?(run), do: run.queued + run.undoing + run.writing > 0

  # The albums in view: every artist's, or the one chosen.
  defp shown(assigns, which) do
    case assigns.artist do
      nil -> assigns[which]
      id -> Enum.filter(assigns[which], &(&1.release.artist_id == id))
    end
  end

  # One line per kind of tag: how many albums, and what it'd say on a few.
  defp by_field(entries) do
    order = Suggestions.fields() ++ Suggestions.track_fields() ++ [:track_ids]

    entries
    |> Enum.flat_map(fn %{release: release, gaps: gaps} -> Enum.map(gaps, &{release, &1}) end)
    |> Enum.group_by(fn {_release, gap} -> gap.field end)
    |> Enum.map(fn {field, rows} ->
      rows = Enum.sort_by(rows, fn {release, _} -> String.downcase(release.title) end)
      %{field: field, rows: rows}
    end)
    |> Enum.sort_by(fn %{field: field} -> Enum.find_index(order, &(&1 == field)) end)
  end

  defp artists(assigns) do
    (assigns.gaps ++ assigns.differs)
    |> Enum.map(& &1.release.artist)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(&String.downcase(&1.name))
  end

  defp field_name(%{field: :track_ids} = assigns), do: ~H"track IDs"
  defp field_name(assigns), do: ~H"<.tag_name field={@field} />"

  defp value(_field, nil), do: nil
  defp value(:track_ids, _), do: "the sources' track IDs"
  defp value(field, value) when is_list(value), do: Tagging.shown(field, value)
  # A track field's row can stand for several tracks: "5 tracks".
  defp value(_field, value) when is_binary(value), do: value
  defp value(field, value), do: Tagging.shown(field, value)

  defp examples(field, rows) do
    rows
    |> Enum.take(3)
    |> Enum.map_join(" · ", fn {release, gap} ->
      "#{release.title}: #{value(field, gap.theirs)}"
    end)
  end

  @impl true
  def handle_async(:recall_page, {:ok, value}, socket),
    do: {:noreply, refreshed_page(socket, value, &show_waiting/2)}

  def handle_async(:recall_page, {:exit, _}, socket), do: {:noreply, socket}

  @impl true
  def render(%{ready?: false} = assigns) do
    ~H"""
    <.loading_page flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]} />
    """
  end

  def render(assigns) do
    empty = by_field(shown(assigns, :gaps))
    chosen = Enum.filter(empty, &MapSet.member?(assigns.chosen, to_string(&1.field)))
    differs = by_field(shown(assigns, :differs))

    assigns =
      assign(assigns,
        empty: empty,
        different: differs,
        artists: artists(assigns),
        tags: chosen |> Enum.map(&length(&1.rows)) |> Enum.sum(),
        albums:
          chosen
          |> Enum.flat_map(fn %{rows: rows} -> Enum.map(rows, &elem(&1, 0).id) end)
          |> Enum.uniq()
          |> length()
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:fill} />
      <.header eyebrow="Manage" icon="hero-tag">
        Fill gaps
        <:subtitle>
          What Discogs and MusicBrainz know that your files don't. Writing happens in the
          background, and each run can be undone here.
        </:subtitle>
      </.header>

      <section :if={@runs != []} id="fill-runs" class="panel mb-4 space-y-2 text-sm">
        <p class="font-semibold">Recent runs</p>
        <div :for={run <- @runs} id={"run-#{run.batch}"} class="flex flex-wrap items-center gap-2">
          <span>{CantellaWeb.Format.datetime(run.at)}</span>
          <span class="text-muted">{run_state(run)}</span>
          <span :if={run.fields != []} class="text-xs text-faint">
            {Enum.join(run.fields, ", ") |> String.replace("_", " ")}
          </span>
          <button
            :if={run.undoing == 0 and (run.queued > 0 or run.albums > run.undone)}
            id={"undo-#{run.batch}"}
            phx-click="undo"
            phx-value-batch={run.batch}
            data-confirm="Undo this run? Every tag it wrote goes back to what it was."
            class="btn btn-xs btn-ghost ml-auto"
          >
            Undo this run
          </button>
        </div>
      </section>

      <form :if={@artists != []} id="fill-scope" phx-change="scope" class="mb-4">
        <label class="flex items-center gap-2 text-sm">
          <span class="text-muted">Albums by</span>
          <select name="artist" class="select select-sm w-72">
            <option value="">every artist</option>
            <option :for={a <- @artists} value={a.id} selected={a.id == @artist}>{a.name}</option>
          </select>
          <span class="text-xs text-faint">Pick one artist to try it on a few albums first.</span>
        </label>
      </form>

      <.empty :if={@empty == [] and @different == []} id="fill-empty">
        No fields that sources agree on.
      </.empty>

      <form
        :if={@empty != []}
        id="fill-form"
        phx-change="choose"
        phx-submit="fill"
        class="panel mb-4 space-y-2"
      >
        <p class="font-semibold">Empty tags</p>
        <p class="text-sm text-muted">
          Your files say nothing here. Untick any kind you don't want, then write.
        </p>
        <label
          :for={row <- @empty}
          id={"empty-#{row.field}"}
          class="flex items-start gap-3 border-t border-base-200 pt-2 text-sm"
        >
          <input
            type="checkbox"
            name="fields[]"
            value={row.field}
            checked={MapSet.member?(@chosen, to_string(row.field))}
            class="checkbox checkbox-sm mt-0.5"
          />
          <span class="w-44 shrink-0 font-medium capitalize"><.field_name field={row.field} /></span>
          <span class="min-w-0 flex-1">
            <span>{ngettext("1 album", "%{count} albums", length(row.rows))}</span>
            <span class="block truncate text-xs text-muted">{examples(row.field, row.rows)}</span>
          </span>
        </label>
        <input type="hidden" name="fields[]" value="" />
        <div class="flex items-center gap-3 pt-2">
          <button
            id="fill-write"
            class="btn btn-primary"
            disabled={@tags == 0}
            data-confirm="This writes to your files. You can undo the whole run on this page."
          >
            {ngettext("Fill %{count} gap", "Fill %{count} gaps", @tags)}
          </button>
          <span class="text-sm text-muted">
            {ngettext("on 1 album", "on %{count} albums", @albums)}
          </span>
        </div>
      </form>

      <section :if={@different != []} id="fill-differs" class="panel space-y-2">
        <p class="font-semibold">Tags that differ</p>
        <p class="text-sm text-muted">
          Your files say one thing and the sources another. Writing replaces your value, so nothing
          is ticked for you.
        </p>
        <div
          :for={row <- @different}
          id={"differs-#{row.field}"}
          class="border-t border-base-200 pt-2"
        >
          <button
            type="button"
            phx-click="open"
            phx-value-field={row.field}
            class="flex w-full items-center gap-3 text-left text-sm"
          >
            <.icon
              name={
                if @open == row.field, do: "hero-chevron-down-mini", else: "hero-chevron-right-mini"
              }
              class="size-4"
            />
            <span class="w-44 shrink-0 font-medium capitalize">
              <.field_name field={row.field} />
            </span>
            <span class="text-muted">{ngettext("1 album", "%{count} albums", length(row.rows))}</span>
          </button>

          <form
            :if={@open == row.field}
            id="differs-form"
            phx-change="pick"
            phx-submit="write-differs"
            class="mt-2 space-y-1 pl-7 text-sm"
          >
            <button type="button" id="pick-all" phx-click="pick-all" class="btn btn-xs btn-ghost">
              Tick all
            </button>
            <label :for={{release, gap} <- row.rows} class="flex items-start gap-2">
              <input
                type="checkbox"
                name="releases[]"
                value={release.id}
                checked={MapSet.member?(@picked, release.id)}
                class="checkbox checkbox-sm mt-0.5"
              />
              <span class="min-w-0 flex-1">
                <.link navigate={~p"/releases/#{release.id}"} class="link link-hover">
                  {release.title}
                </.link>
                <span :if={release.artist} class="text-xs text-faint">{release.artist.name}</span>
                <span class="block">
                  <span :if={gap.ours not in [nil, "", []]} class="text-muted line-through">
                    {value(row.field, gap.ours)}
                  </span>
                  → {value(row.field, gap.theirs)}
                  <span class="text-xs text-muted">
                    · {Enum.map_join(gap.sources, " and ", &Suggestions.source_name/1)}
                  </span>
                </span>
              </span>
            </label>
            <input type="hidden" name="releases[]" value="" />
            <button
              id="differs-write"
              class="btn btn-sm btn-primary"
              disabled={MapSet.size(@picked) == 0}
              data-confirm="This replaces values in your files. You can undo the whole run on this page."
            >
              {ngettext("Write 1 album", "Write %{count} albums", MapSet.size(@picked))}
            </button>
          </form>
        </div>
      </section>
    </Layouts.app>
    """
  end

  defp run_state(%{undoing: n}) when n > 0,
    do: ngettext("Undoing: 1 album to go", "Undoing: %{count} albums to go", n)

  defp run_state(%{queued: n, albums: done}) when n > 0,
    do: "Working: #{done} of #{done + n} albums"

  defp run_state(%{writing: n, albums: albums}) when n > 0,
    do: "Writing files: #{albums - n} of #{albums} albums"

  defp run_state(%{undone: n, albums: n}) when n > 0, do: "Undone"
  defp run_state(%{albums: n}), do: ngettext("1 album written", "%{count} albums written", n)

  @impl true
  def handle_event("scope", %{"artist" => id}, socket) do
    id = if id == "", do: nil, else: id
    {:noreply, socket |> assign(artist: id, open: nil) |> choose_all()}
  end

  def handle_event("choose", %{"fields" => fields}, socket),
    do: {:noreply, assign(socket, chosen: fields |> MapSet.new() |> MapSet.delete(""))}

  def handle_event("fill", %{"fields" => fields}, socket) do
    wanted =
      for %{release: release, gaps: gaps} <- shown(socket.assigns, :gaps),
          found = for(%{field: f} <- gaps, to_string(f) in fields, do: f),
          found != [],
          into: %{},
          do: {release.id, found}

    start(socket, wanted, [:gap])
  end

  def handle_event("open", %{"field" => name}, socket) do
    field =
      Enum.find(
        Suggestions.fields() ++ Suggestions.track_fields(),
        &(to_string(&1) == name)
      )

    open = if socket.assigns.open == field, do: nil, else: field
    {:noreply, assign(socket, open: open, picked: MapSet.new())}
  end

  def handle_event("pick", %{"releases" => ids}, socket),
    do: {:noreply, assign(socket, picked: ids |> MapSet.new() |> MapSet.delete(""))}

  def handle_event("pick-all", _params, socket) do
    ids =
      for %{release: release, gaps: gaps} <- shown(socket.assigns, :differs),
          Enum.any?(gaps, &(&1.field == socket.assigns.open)),
          do: release.id

    {:noreply, assign(socket, picked: MapSet.new(ids))}
  end

  def handle_event("write-differs", %{"releases" => ids}, socket) do
    field = socket.assigns.open

    wanted =
      for %{release: release, gaps: gaps} <- shown(socket.assigns, :differs),
          release.id in ids,
          Enum.any?(gaps, &(&1.field == field)),
          into: %{},
          do: {release.id, [field]}

    start(socket, wanted, [:differs])
  end

  def handle_event("undo", %{"batch" => batch}, socket) do
    case Suggestions.undo_fill(socket.assigns.current_scope, batch) do
      :ok -> {:noreply, socket |> put_flash(:info, "Undoing that run.") |> load_runs()}
      {:error, _} -> {:noreply, put_flash(socket, :error, "That couldn't be done.")}
    end
  end

  # What was just queued is left off until the run is over and the list is
  # worked out again.
  defp start(socket, wanted, kinds) do
    case Suggestions.start_fill(socket.assigns.current_scope, wanted, kinds) do
      {:ok, _batch} ->
        which = if kinds == [:gap], do: :gaps, else: :differs

        left =
          Enum.map(socket.assigns[which], fn entry ->
            fields = Map.get(wanted, entry.release.id, [])
            %{entry | gaps: Enum.reject(entry.gaps, &(&1.field in fields))}
          end)
          |> Enum.reject(&(&1.gaps == []))

        message =
          ngettext(
            "Writing tags to 1 album.",
            "Writing tags to %{count} albums.",
            map_size(wanted)
          )

        {:noreply,
         socket
         |> assign(which, left)
         |> choose_all()
         |> put_flash(:info, message)
         |> load_runs()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Tick something first.")}
    end
  end

  @impl true
  def handle_info(:tick, socket) do
    socket = socket |> assign(ticking: false) |> load_runs()

    # A finished run changes what's still missing.
    {:noreply, if(socket.assigns.ticking, do: socket, else: load(socket))}
  end

  def handle_info(:activity_changed, socket), do: {:noreply, load_runs(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}
end
