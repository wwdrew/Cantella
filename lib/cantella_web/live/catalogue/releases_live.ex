defmodule CantellaWeb.Catalogue.ReleasesLive do
  @moduledoc """
  Albums (#169): everything you hold, as BookOrbit lays out its library.
  Editions of an album share one cover. A toolbar searches, sorts, and
  narrows by format family or library; an A–Z rail jumps by the sort; more
  load as you scroll. From Metadata → Completeness it lists the Releases
  missing a field, or whose files hold it differently.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.BoxSetComponents
  import CantellaWeb.CatalogueComponents

  alias Cantella.{Catalogue, Library, SmartViews}
  alias Cantella.Catalogue.{Completeness, Health, ReleaseMerge}
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  # How many more load each time the end of the grid comes into view.
  @step 48

  @sorts [artist: "Artist", title: "Title", year: "Year", added: "Recently added"]
  @families [lossless: "Lossless", hires: "Hi-res", lossy: "Lossy"]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Cantella.Catalogue.Grouping.subscribe()
      Library.subscribe_scans()
      Cantella.Activity.subscribe()
    end

    scope = socket.assigns.current_scope
    {:ok, roots} = Library.list_storage_roots(scope)
    {:ok, families} = Catalogue.album_families(scope)
    {:ok, totals} = Catalogue.album_totals(scope)
    {:ok, views} = SmartViews.list_smart_views(scope)

    {:ok,
     assign(socket,
       page_title: "Albums",
       views: views,
       view_error: nil,
       selecting: false,
       selected: MapSet.new(),
       merge: nil,
       complete: nil,
       fine: nil,
       fine_kinds: [],
       roots: roots,
       families: families,
       totals: totals,
       limit: @step,
       refresh?: false
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    # From Metadata → Completeness: the Releases missing a field, or
    # whose files hold it differently.
    filter =
      Enum.find_value(
        [
          stage: params["stage"],
          missing: params["missing"],
          mixed: params["mixed"],
          check: params["check"]
        ],
        fn
          {:stage, stage} when is_binary(stage) ->
            if stage in ["finished" | Enum.map(Cantella.Issues.stages(), &Atom.to_string/1)],
              do: {:stage, stage}

          {:check, check} when is_binary(check) ->
            if check in ["any", "missing_tracks", "wrong", "differs" | Health.checks()],
              do: {:check, check}

          {which, field} when is_binary(field) and which in [:missing, :mixed] ->
            if field in Completeness.field_names(), do: {which, field}

          _ ->
            nil
        end
      )

    opts = [
      q: params["q"],
      sort: pick(params["sort"], Keyword.keys(@sorts), :artist),
      dir: pick(params["dir"], [:asc, :desc], :asc),
      family: pick(params["family"], Keyword.keys(@families), nil),
      root: Enum.find_value(socket.assigns.roots, &(&1.id == params["root"] && &1.id))
    ]

    {:noreply,
     socket
     |> assign(
       filter: filter,
       opts: opts,
       view: if(params["view"] == "list", do: :list, else: :grid),
       limit: @step
     )
     |> load()}
  end

  defp pick(nil, _allowed, default), do: default

  defp pick(value, allowed, default),
    do: Enum.find(allowed, default, &(Atom.to_string(&1) == value))

  @impl true
  def handle_info({:release_groups, :changed}, socket), do: {:noreply, soft_reload(socket)}
  def handle_info({:scan, _}, socket), do: schedule_reload(socket)
  def handle_info(:activity_changed, socket), do: schedule_reload(socket)
  def handle_info({:progress, _, _}, socket), do: schedule_reload(socket)
  def handle_info(:reload, socket), do: {:noreply, soft_reload(assign(socket, :refresh?, false))}
  def handle_info(_other, socket), do: {:noreply, socket}

  defp schedule_reload(%{assigns: %{refresh?: true}} = socket), do: {:noreply, socket}

  defp schedule_reload(socket) do
    Process.send_after(self(), :reload, 1_200)
    {:noreply, assign(socket, :refresh?, true)}
  end

  defp soft_reload(socket) do
    scope = socket.assigns.current_scope
    {:ok, families} = Catalogue.album_families(scope)
    {:ok, totals} = Catalogue.album_totals(scope)

    socket
    |> assign(families: families, totals: totals, limit: max(socket.assigns.limit, @step))
    |> load()
  end

  @impl true
  def handle_event("select-mode", _params, socket),
    do:
      {:noreply,
       assign(socket, selecting: !socket.assigns.selecting, selected: MapSet.new(), merge: nil)}

  def handle_event("box-create", %{"name" => name}, socket) do
    ids = MapSet.to_list(socket.assigns.selected)

    case Cantella.BoxSets.create(socket.assigns.current_scope, name, ids) do
      {:ok, box} ->
        {:noreply, push_navigate(socket, to: ~p"/box-sets/#{box.id}")}

      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, message)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "That couldn't be done.")}
    end
  end

  def handle_event("merge-preview", _params, socket) do
    case ReleaseMerge.plan_many(
           socket.assigns.current_scope,
           MapSet.to_list(socket.assigns.selected)
         ) do
      {:ok, merge} ->
        {:noreply, assign(socket, :merge, merge)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, merge_problem(reason))}
    end
  end

  def handle_event("merge-cancel", _params, socket), do: {:noreply, assign(socket, :merge, nil)}

  # Albums with tracks missing: search for a complete copy of each, after a
  # look at the list. Taken back with Undo while nothing is grabbed yet.
  def handle_event("complete-preview", _params, socket) do
    scope = socket.assigns.current_scope
    missing = Cantella.Catalogue.MissingTracks.all_missing()

    case Cantella.Acquisition.Upgrades.completion_plan(scope, Map.keys(missing)) do
      {:ok, releases} ->
        {:noreply,
         assign(socket,
           complete: %{
             releases: Enum.map(releases, &{&1, missing[&1.id]}),
             wanted: nil
           }
         )}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Only an Editor can do that.")}
    end
  end

  def handle_event("complete-cancel", _params, socket),
    do: {:noreply, assign(socket, :complete, nil)}

  def handle_event(
        "complete-confirm",
        _params,
        %{assigns: %{complete: %{releases: pairs}}} = socket
      ) do
    case Cantella.Acquisition.Upgrades.complete_many(
           socket.assigns.current_scope,
           Enum.map(pairs, &elem(&1, 0))
         ) do
      {:ok, ids} -> {:noreply, assign(socket, :complete, %{releases: [], wanted: ids})}
      _ -> {:noreply, put_flash(socket, :error, "That couldn't be Wanted.")}
    end
  end

  def handle_event("complete-undo", _params, %{assigns: %{complete: %{wanted: ids}}} = socket)
      when is_list(ids) do
    {:ok, kept} = Cantella.Acquisition.Upgrades.undo_complete(socket.assigns.current_scope, ids)

    message =
      if kept == 0,
        do: "Taken off Wanted. Nothing was grabbed.",
        else:
          "Taken off Wanted, except #{kept} that already have a download. Remove those on the Downloads page."

    {:noreply, socket |> assign(:complete, nil) |> put_flash(:info, message)}
  end

  # A kind of problem said to be fine on every album shown that has it:
  # after a look at the list, and taken back with Undo.
  def handle_event("fine-preview", %{"kind" => kind}, socket) do
    case Enum.find(socket.assigns.fine_kinds, &(Atom.to_string(&1.kind) == kind)) do
      nil ->
        {:noreply, put_flash(socket, :error, "That isn't on any of these albums.")}

      found ->
        {:noreply,
         assign(socket,
           fine: %{
             kind: found.kind,
             title: found.title,
             albums: Cantella.Severity.Releases.describe(found.ids),
             done: nil
           }
         )}
    end
  end

  def handle_event("fine-cancel", _params, socket), do: {:noreply, assign(socket, :fine, nil)}

  def handle_event("fine-confirm", _params, %{assigns: %{fine: %{done: nil} = fine}} = socket) do
    ids = Enum.map(fine.albums, & &1.id)

    case Cantella.Severity.Releases.acknowledge_many(
           socket.assigns.current_scope,
           ids,
           fine.kind
         ) do
      {:ok, marked} -> {:noreply, socket |> assign(:fine, %{fine | done: marked}) |> load()}
      _ -> {:noreply, put_flash(socket, :error, "That couldn't be marked.")}
    end
  end

  def handle_event("fine-undo", _params, %{assigns: %{fine: %{done: marked} = fine}} = socket)
      when is_list(marked) do
    :ok =
      Cantella.Severity.Releases.unacknowledge_many(
        socket.assigns.current_scope,
        marked,
        fine.kind
      )

    {:noreply,
     socket
     |> assign(:fine, nil)
     |> load()
     |> put_flash(:info, "Taken back: those lines show again.")}
  end

  def handle_event("merge-confirm", _params, %{assigns: %{merge: %{} = merge}} = socket) do
    case ReleaseMerge.merge_many(socket.assigns.current_scope, merge) do
      :ok ->
        {:noreply,
         socket
         |> assign(merge: nil, selected: MapSet.new(), selecting: false)
         |> put_flash(
           :info,
           "Merging: the tags are being written. The albums join up when it finishes."
         )}

      _ ->
        {:noreply, put_flash(socket, :error, "That couldn't be merged.")}
    end
  end

  # A Release Group selects every edition in it.
  def handle_event("select", %{"ids" => ids}, socket) do
    ids = String.split(ids, ",")
    selected = socket.assigns.selected

    selected =
      if Enum.all?(ids, &MapSet.member?(selected, &1)),
        do: Enum.reduce(ids, selected, &MapSet.delete(&2, &1)),
        else: Enum.reduce(ids, selected, &MapSet.put(&2, &1))

    {:noreply, assign(socket, :selected, selected)}
  end

  def handle_event("search", %{"q" => q}, socket),
    do:
      {:noreply,
       push_patch(socket, to: albums_path(socket.assigns.opts, socket.assigns.view, q: q))}

  def handle_event("save-view", %{"name" => name}, socket) do
    scope = socket.assigns.current_scope

    case SmartViews.create_smart_view(scope, %{name: name, params: current_params(socket.assigns)}) do
      {:ok, _view} ->
        {:ok, views} = SmartViews.list_smart_views(scope)
        {:noreply, assign(socket, views: views, view_error: nil)}

      {:error, changeset} ->
        {:noreply, assign(socket, :view_error, first_error(changeset))}
    end
  end

  def handle_event("delete-view", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    :ok = SmartViews.delete_smart_view(scope, id)
    {:ok, views} = SmartViews.list_smart_views(scope)
    {:noreply, assign(socket, views: views)}
  end

  def handle_event("more", _params, %{assigns: %{total: total, limit: limit}} = socket)
      when limit < total,
      do: {:noreply, socket |> assign(:limit, limit + @step) |> load_albums()}

  def handle_event("more", _params, socket), do: {:noreply, socket}

  # Loads as far as the letter, then scrolls to it.
  def handle_event("jump", %{"letter" => letter}, socket) do
    {:ok, before} =
      Catalogue.albums_before(socket.assigns.current_scope, socket.assigns.opts, letter)

    socket =
      if before + @step > socket.assigns.limit,
        do: socket |> assign(:limit, before + @step) |> load(),
        else: socket

    {:noreply, push_event(socket, "scroll-to", %{id: "letter-#{letter}"})}
  end

  defp load(%{assigns: %{filter: {which, field}}} = socket) do
    scope = socket.assigns.current_scope
    {:ok, ids} = filtered_ids(scope, which, field)
    {:ok, result} = Catalogue.list_releases(scope, page: 1, per_page: 500, ids: ids)

    assign(socket,
      entries: result.entries,
      total: result.total,
      letters: [],
      states: Cantella.Severity.Releases.cover_states(scope),
      fine_kinds: Cantella.Severity.Releases.acknowledgeable(scope, ids)
    )
  end

  defp load(socket) do
    socket
    |> load_albums()
    |> assign(
      boxes: matching_boxes(socket.assigns),
      box_suggestions: length(Cantella.BoxSets.suggestions())
    )
  end

  # Just the albums: scrolling for more leaves the boxes as they were.
  defp load_albums(socket) do
    {:ok, result} =
      Catalogue.browse_albums(
        socket.assigns.current_scope,
        Keyword.put(socket.assigns.opts, :limit, socket.assigns.limit)
      )

    assign(socket,
      entries: result.entries,
      total: result.total,
      letters: result.letters,
      states: Cantella.Severity.Releases.cover_states(socket.assigns.current_scope)
    )
  end

  # Boxes show whole; a search matches the box, its artist or an album in it.
  defp matching_boxes(%{opts: opts, current_scope: scope}) do
    if opts[:family] || opts[:root] do
      []
    else
      {:ok, boxes} = Cantella.BoxSets.list(scope)
      wanted = String.downcase(opts[:q] || "")

      Enum.filter(boxes, fn box ->
        wanted == "" or
          Enum.any?(
            [box.name | Enum.flat_map(box.releases, &[&1.title, &1.artist && &1.artist.name])],
            &(&1 && String.contains?(String.downcase(&1), wanted))
          )
      end)
    end
  end

  # This page's address with some options changed, dropping the defaults.
  defp albums_path(opts, view, changes) do
    opts = Keyword.merge(opts, changes)

    params =
      [
        q: opts[:q],
        sort: opts[:sort] != :artist && opts[:sort],
        dir: opts[:dir] != :asc && opts[:dir],
        family: opts[:family],
        root: opts[:root],
        view: Keyword.get(changes, :view, view) == :list && :list
      ]
      |> Enum.reject(fn {_key, value} -> value in [nil, false, ""] end)

    ~p"/releases?#{params}"
  end

  defp filtered_ids(_scope, :stage, stage), do: {:ok, Cantella.StageCounts.release_ids(stage)}

  defp filtered_ids(_scope, :check, "missing_tracks"),
    do: {:ok, Cantella.Catalogue.MissingTracks.release_ids()}

  defp filtered_ids(scope, :check, check) when check in ["wrong", "differs"] do
    level = String.to_existing_atom(check)

    {:ok,
     for(
       {id, %{reasons: reasons}} <- Cantella.Severity.Releases.states(scope),
       Enum.any?(reasons, &(&1.level == level)),
       do: id
     )}
  end

  defp filtered_ids(scope, :check, check), do: Health.release_ids(scope, check)
  defp filtered_ids(scope, which, field), do: Completeness.release_ids(scope, which, field)

  # What this page is showing, as the query parameters that reopen it.
  defp current_params(%{filter: {which, field}}), do: %{Atom.to_string(which) => field}

  defp current_params(%{opts: opts}) do
    defaults = [sort: :artist, dir: :asc]

    for {key, value} <- Keyword.take(opts, [:q, :sort, :dir, :family, :root]),
        value not in [nil, ""],
        defaults[key] != value,
        into: %{},
        do: {Atom.to_string(key), to_string(value)}
  end

  defp first_error(changeset) do
    {field, {message, _opts}} = hd(changeset.errors)

    if field == :params,
      do: "Nothing to save: pick a search or filter first.",
      else: "Name #{message}"
  end

  defp view_path(view), do: ~p"/releases?#{view.params}"

  defp saved?(views, params), do: Enum.any?(views, &(&1.params == params))

  attr :views, :list, required: true
  attr :params, :map, required: true
  attr :error, :string, default: nil

  defp smart_views(assigns) do
    ~H"""
    <div :if={@views != []} class="dropdown dropdown-end">
      <div tabindex="0" role="button" id="smart-views" class="btn btn-sm btn-ghost gap-1">
        <.icon name="hero-bookmark" class="size-4" /> Views
        <span class="tabular-nums text-muted">{length(@views)}</span>
        <.icon name="hero-chevron-down-mini" class="size-4" />
      </div>
      <ul
        tabindex="0"
        class="dropdown-content menu z-30 mt-2 w-64 rounded-box border border-base-300 bg-base-200 p-2 shadow-lg"
      >
        <li :for={view <- @views} id={"smart-view-#{view.id}"} class="flex flex-row items-center">
          <.link patch={view_path(view)} class={["flex-1", view.params == @params && "menu-active"]}>
            {view.name}
          </.link>
          <button
            type="button"
            phx-click="delete-view"
            phx-value-id={view.id}
            data-confirm={"Delete the view “#{view.name}”?"}
            class="btn btn-ghost btn-xs btn-square"
            title="Delete this view"
          >
            <.icon name="hero-x-mark-mini" class="size-4" />
          </button>
        </li>
      </ul>
    </div>

    <div :if={@params != %{} and !saved?(@views, @params)} class="dropdown dropdown-end">
      <div tabindex="0" role="button" id="save-view" class="btn btn-sm btn-ghost gap-1">
        <.icon name="hero-bookmark-square" class="size-4" /> Save view
      </div>
      <form
        id="save-view-form"
        phx-submit="save-view"
        tabindex="0"
        class="dropdown-content z-30 mt-2 w-64 space-y-2 rounded-box border border-base-300 bg-base-200 p-3 shadow-lg"
      >
        <input
          type="text"
          name="name"
          maxlength="60"
          required
          placeholder="Name this view"
          class="input input-sm w-full"
          autocomplete="off"
        />
        <p :if={@error} id="save-view-error" class="text-xs text-error">{@error}</p>
        <button type="submit" class="btn btn-sm btn-primary w-full">Save</button>
      </form>
    </div>
    """
  end

  defp filter_title({:stage, "shape"}), do: "Releases waiting on their files"
  defp filter_title({:stage, "tags"}), do: "Releases waiting on their tags"
  defp filter_title({:stage, "finishing"}), do: "Releases waiting to be finished"
  defp filter_title({:stage, "finished"}), do: "Releases finished this week"
  defp filter_title({:check, "any"}), do: "Releases with something to fix"
  defp filter_title({:check, "tags"}), do: "Releases with incomplete tags"
  defp filter_title({:check, "links"}), do: "Releases not linked to MusicBrainz or Discogs"
  defp filter_title({:check, "artwork"}), do: "Releases with art problems"
  defp filter_title({:check, "replaygain"}), do: "Releases with ReplayGain missing or out of date"
  defp filter_title({:check, "missing_tracks"}), do: "Releases with tracks missing"

  defp filter_title({:check, "matches"}),
    do: "Releases linked to a MusicBrainz release that looks wrong"

  defp filter_title({:check, "wrong"}), do: "Releases with something wrong"
  defp filter_title({:check, "differs"}), do: "Releases with a detail that differs"
  defp filter_title({:check, "rips"}), do: "Releases with files that differ from their rip log"

  defp filter_title({:missing, "musicbrainz"}), do: "Releases with no MusicBrainz release"
  defp filter_title({:missing, "discogs"}), do: "Releases with no Discogs release"

  defp filter_title({:missing, field}) when field in ~w(title artist track),
    do: "Releases with Tracks missing a #{Cantella.Tagging.label(String.to_existing_atom(field))}"

  defp filter_title({:missing, field}),
    do: "Releases with no #{Cantella.Tagging.label(String.to_existing_atom(field))}"

  defp filter_title({:mixed, field}),
    do: "Releases whose files differ on #{Cantella.Tagging.label(String.to_existing_atom(field))}"

  @impl true
  def render(%{filter: {_which, _field}} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Albums" icon="hero-funnel">
        {filter_title(@filter)}
        <:meta>{ngettext("1 Release", "%{count} Releases", @total)}</:meta>
        <:actions>
          <.smart_views views={@views} params={current_params(assigns)} error={@view_error} />
          <.link navigate={~p"/metadata"} class="btn btn-ghost btn-sm">Back to Metadata</.link>
          <.link id="releases-clear-filter" patch={~p"/releases"} class="btn btn-ghost btn-sm">
            All albums
          </.link>
        </:actions>
      </.header>

      <.complete_panel
        :if={
          @filter == {:check, "missing_tracks"} and
            Cantella.Authorization.can?(@current_scope, :edit_library) and
            Cantella.Acquisition.configured?()
        }
        complete={@complete}
      />

      <.fine_panel
        :if={
          match?({:check, _}, @filter) and @fine_kinds != [] and
            Cantella.Authorization.can?(@current_scope, :edit_library)
        }
        kinds={@fine_kinds}
        fine={@fine}
      />

      <.cover_grid id="filtered-releases">
        <.release_card :for={release <- @entries} release={release} states={@states} />
      </.cover_grid>
    </Layouts.app>
    """
  end

  def render(assigns) do
    assigns = assign(assigns, sorts: @sorts, family_names: @families)

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.albums_header
        total={@total}
        totals={@totals}
        current_scope={@current_scope}
        selecting={@selecting}
        selected={@selected}
      />

      <.merge_preview merge={@merge} />

      <.albums_toolbar
        opts={@opts}
        sorts={@sorts}
        view={@view}
        family_names={@family_names}
        families={@families}
        roots={@roots}
        views={@views}
        current_params={current_params(assigns)}
        view_error={@view_error}
        current_scope={@current_scope}
        total={@total}
        selecting={@selecting}
      />

      <.box_sets_found box_suggestions={@box_suggestions} boxes={@boxes} />

      <.album_results
        total={@total}
        opts={@opts}
        view={@view}
        entries={@entries}
        selecting={@selecting}
        selected={@selected}
        letters={@letters}
        states={@states}
      />
    </Layouts.app>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".LoadMore">
      export default {
        mounted() { this.arm() },
        updated() { this.arm() },
        destroyed() { this.obs && this.obs.disconnect() },
        // One batch each time the dots come near the screen; looks again
        // only once the batch has arrived. Never moves the page itself.
        arm() {
          this.obs && this.obs.disconnect()
          this.obs = new IntersectionObserver(([e]) => {
            if (e.isIntersecting) {
              this.obs.disconnect()
              this.pushEvent("more", {}, () => this.arm())
            }
          }, {rootMargin: "600px"})
          this.obs.observe(this.el)
        }
      }
    </script>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".ScrollTo">
      export default {
        mounted() {
          this.handleEvent("scroll-to", ({id}) =>
            requestAnimationFrame(() => document.getElementById(id)?.scrollIntoView({behavior: "smooth", block: "start"})))
        }
      }
    </script>
    """
  end

  attr :entry, :map, required: true
  attr :selected, :any, required: true
  attr :list, :boolean, default: false

  # While selecting, a layer over the whole album: a click selects it rather
  # than opening it, and a selected one is tinted, ringed and ticked. It
  # sits over the card, so nothing moves when selecting starts.
  defp select_box(assigns) do
    assigns =
      assign(
        assigns,
        :on,
        Enum.all?(assigns.entry.releases, &MapSet.member?(assigns.selected, &1.id))
      )

    ~H"""
    <button
      type="button"
      id={"select-#{hd(@entry.releases).id}"}
      phx-click="select"
      phx-value-ids={Enum.map_join(@entry.releases, ",", & &1.id)}
      aria-pressed={to_string(@on)}
      aria-label={"Select #{hd(@entry.releases).title}"}
      class={[
        "group/select absolute z-10 cursor-pointer rounded-box text-left transition",
        if(@list, do: "inset-0", else: "-inset-1.5"),
        if(@on,
          do: "bg-primary/15 ring-2 ring-primary",
          else: "hover:bg-base-content/5 hover:ring-1 hover:ring-base-content/20"
        )
      ]}
    >
      <span class={[
        "absolute grid size-6 place-items-center rounded-full border-2 shadow-md transition",
        if(@list, do: "left-2 top-1/2 -translate-y-1/2", else: "left-3.5 top-3.5"),
        if(@on,
          do: "border-primary bg-primary text-primary-content",
          else: "border-white/80 bg-black/40 text-transparent group-hover/select:text-white/70"
        )
      ]}>
        <.icon name="hero-check-mini" class="size-4" />
      </span>
    </button>
    """
  end

  attr :entry, :map, required: true
  attr :states, :map, default: %{}

  # One album as a line of the list view.
  defp album_row(assigns) do
    first = hd(assigns.entry.releases)
    multi? = length(assigns.entry.releases) > 1

    assigns =
      assign(assigns,
        first: first,
        path:
          if(multi? and first.release_group_id,
            do: ~p"/albums/#{first.release_group_id}",
            else: ~p"/releases/#{first.id}"
          )
      )

    ~H"""
    <.link navigate={@path} class="flex min-w-0 flex-1 items-center gap-3">
      <.cover
        hash={@first.artwork_hash}
        alt={@first.title}
        state={Cantella.Severity.Releases.merge(for r <- @entry.releases, do: @states[r.id])}
        class="size-12 shrink-0"
      />
      <div class="min-w-0 flex-1">
        <p class="truncate font-medium">{@first.title}</p>
        <p class="truncate text-xs text-muted">
          {@first.artist && @first.artist.name}
          <span :if={@first.year}>· {@first.year}</span>
        </p>
      </div>
      <span :if={length(@entry.releases) > 1} class="badge badge-sm badge-ghost">
        {length(@entry.releases)} editions
      </span>
      <.source_marks
        sources={@entry.releases |> Enum.flat_map(& &1.linked) |> Enum.uniq() |> Enum.sort()}
        class="shrink-0"
        columns
      />
      <span class="hidden min-w-20 justify-end gap-1 sm:flex">
        <span
          :for={type <- @entry.releases |> Enum.flat_map(& &1.file_types) |> Enum.uniq()}
          class="badge badge-sm badge-ghost"
        >
          {Format.file_type(type)}
        </span>
      </span>
    </.link>
    """
  end

  # The first album of each letter carries its anchor, for the rail.
  defp letter_anchor(entries, i) do
    entry = Enum.at(entries, i)
    previous = i > 0 && Enum.at(entries, i - 1)

    cond do
      is_nil(entry.letter) -> nil
      previous && previous.letter == entry.letter -> nil
      true -> "letter-#{entry.letter}"
    end
  end

  defp filtering?(opts),
    do: opts[:q] not in [nil, ""] or not is_nil(opts[:family]) or not is_nil(opts[:root])

  defp flip(:asc), do: :desc
  defp flip(:desc), do: :asc

  defp family_bg(:lossless), do: "bg-(--color-lossless)"
  defp family_bg(:hires), do: "bg-(--color-hires)"
  defp family_bg(:lossy), do: "bg-(--color-lossy)"

  defp root_name(_roots, nil), do: "All libraries"

  defp root_name(roots, id),
    do: Enum.find_value(roots, "All libraries", &(&1.id == id && &1.name))

  defp compact(n) when n >= 1000,
    do: "#{:erlang.float_to_binary(n / 1000, decimals: 1) |> String.trim_trailing(".0")}K"

  defp compact(n), do: "#{n}"

  defp merge_problem(:too_few), do: "Select at least two releases to merge."
  defp merge_problem(:different_artists), do: "They have to be by the same artist."

  defp merge_problem(:no_id),
    do: "None of them has a MusicBrainz release ID to share, so link one to MusicBrainz first."

  defp merge_problem(:unchanged), do: "Their files already agree, so there's nothing to merge."
  defp merge_problem(_), do: "That couldn't be merged."

  attr :total, :any, required: true
  attr :totals, :any, required: true
  attr :current_scope, :any, required: true
  attr :selecting, :any, required: true
  attr :selected, :any, required: true

  defp albums_header(assigns) do
    ~H"""
    <.header eyebrow="Browse" icon="hero-rectangle-stack">
      Albums
      <:meta>
        {ngettext("1 album", "%{count} albums", @total)}
        <span :if={@totals.size > 0}>
          · {Format.size(@totals.size)} · {Format.playing_time(@totals.duration_ms)}
        </span>
      </:meta>
      <:actions :if={Cantella.Authorization.can?(@current_scope, :edit_library) and @total > 0}>
        <.link
          :if={@selecting and MapSet.size(@selected) > 0}
          id="releases-convert"
          navigate={~p"/releases/convert?#{[ids: Enum.join(@selected, ",")]}"}
          class="btn btn-sm btn-primary"
        >
          Convert {ngettext("1 Release", "%{count} Releases", MapSet.size(@selected))}…
        </.link>
        <button
          :if={@selecting and MapSet.size(@selected) > 1}
          id="releases-merge"
          phx-click="merge-preview"
          class="btn btn-sm"
        >
          Merge {MapSet.size(@selected)} Releases into one…
        </button>
        <form
          :if={@selecting and MapSet.size(@selected) > 1}
          id="box-create"
          phx-submit="box-create"
          class="join"
        >
          <input
            type="text"
            name="name"
            required
            placeholder="Box set name"
            class="input input-sm join-item w-40"
            autocomplete="off"
          />
          <button class="btn btn-sm join-item">Make a box set</button>
        </form>
      </:actions>
    </.header>
    """
  end

  attr :complete, :any, required: true

  defp complete_panel(assigns) do
    ~H"""
    <div id="complete-panel" class="alert mb-3 text-sm">
      <.icon name="hero-magnifying-glass" class="size-5" />
      <div class="space-y-2">
        <%= cond do %>
          <% @complete == nil -> %>
            <p>
              Cantella can search for a complete copy of each of these albums. A copy it finds is
              imported beside yours, which is never changed or deleted.
            </p>
            <button id="complete-preview" phx-click="complete-preview" class="btn btn-sm">
              Look at the list…
            </button>
          <% @complete.wanted != nil -> %>
            <p id="complete-done">
              Wanted: searching for {ngettext("1 album", "%{count} albums", length(@complete.wanted))}.
              Watch them on the Wanted page.
            </p>
            <div class="flex gap-2">
              <.link navigate={~p"/wanted?tab=cutoff"} class="btn btn-sm">See them</.link>
              <button id="complete-undo" phx-click="complete-undo" class="btn btn-sm btn-ghost">
                Undo
              </button>
            </div>
          <% @complete.releases == [] -> %>
            <p id="complete-none">
              Nothing to search for: each of these is already Wanted, or isn't filed under an artist.
            </p>
            <button phx-click="complete-cancel" class="btn btn-sm btn-ghost">Close</button>
          <% true -> %>
            <p>Search for a complete copy of these {length(@complete.releases)} albums?</p>
            <ul id="complete-list" class="list-disc pl-5">
              <li :for={{release, missing} <- @complete.releases}>
                {release.title}: {elem(Cantella.Catalogue.MissingTracks.describe(missing), 0)} missing
              </li>
            </ul>
            <div class="flex gap-2">
              <button
                id="complete-confirm"
                phx-click="complete-confirm"
                class="btn btn-sm btn-primary"
              >
                Yes, search for them
              </button>
              <button phx-click="complete-cancel" class="btn btn-sm btn-ghost">Cancel</button>
            </div>
        <% end %>
      </div>
    </div>
    """
  end

  attr :kinds, :list, required: true
  attr :fine, :any, required: true

  defp fine_panel(assigns) do
    ~H"""
    <div id="fine-panel" class="alert mb-3 text-sm">
      <.icon name="hero-check-circle" class="size-5" />
      <div class="space-y-2">
        <%= cond do %>
          <% @fine == nil -> %>
            <p>
              If one of these lines is fine as it is on all of the albums here, say so once.
              Nothing is changed in your files, and you can take it back.
            </p>
            <form id="fine-form" phx-submit="fine-preview" class="flex flex-wrap items-center gap-2">
              <select name="kind" class="select select-sm">
                <option :for={k <- @kinds} value={k.kind}>
                  {k.title} ({ngettext("1 album", "%{count} albums", length(k.ids))})
                </option>
              </select>
              <button id="fine-preview" class="btn btn-sm">Look at the list…</button>
            </form>
          <% @fine.done != nil -> %>
            <p id="fine-done">
              Marked fine on {ngettext("1 album", "%{count} albums", length(@fine.done))}:
              “{@fine.title}”. It stays hidden until you show it again on the album.
            </p>
            <button id="fine-undo" phx-click="fine-undo" class="btn btn-sm btn-ghost">Undo</button>
          <% true -> %>
            <p>Say “{@fine.title}” is fine on these {length(@fine.albums)} albums?</p>
            <ul id="fine-list" class="list-disc pl-5">
              <li :for={a <- @fine.albums}>{a.artist} — {a.title}</li>
            </ul>
            <div class="flex gap-2">
              <button id="fine-confirm" phx-click="fine-confirm" class="btn btn-sm btn-primary">
                Yes, it's fine
              </button>
              <button phx-click="fine-cancel" class="btn btn-sm btn-ghost">Cancel</button>
            </div>
        <% end %>
      </div>
    </div>
    """
  end

  attr :merge, :any, required: true

  defp merge_preview(assigns) do
    ~H"""
    <div :if={@merge} id="merge-preview" class="alert mb-3 text-sm">
      <.icon name="hero-arrows-pointing-in" class="size-5" />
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
    """
  end

  attr :opts, :any, required: true
  attr :sorts, :any, required: true
  attr :view, :any, required: true
  attr :family_names, :any, required: true
  attr :families, :any, required: true
  attr :roots, :any, required: true
  attr :views, :any, required: true
  attr :current_params, :any, required: true
  attr :view_error, :any, required: true
  attr :current_scope, :any, required: true
  attr :total, :any, required: true
  attr :selecting, :any, required: true

  defp albums_toolbar(assigns) do
    ~H"""
    <div
      id="albums-toolbar"
      class="sticky top-2 z-20 flex flex-wrap items-center gap-2 rounded-2xl border border-base-300 bg-base-200/85 p-2 shadow-lg backdrop-blur"
    >
      <form id="albums-search" phx-change="search" phx-submit="search" class="min-w-56 flex-1">
        <label class="input input-sm w-full border-base-300 bg-base-100/60">
          <.icon name="hero-magnifying-glass" class="size-4 opacity-60" />
          <input
            type="search"
            name="q"
            value={@opts[:q]}
            placeholder="Search albums and artists"
            phx-debounce="250"
            class="grow"
            autocomplete="off"
          />
        </label>
      </form>

      <div class="dropdown dropdown-end">
        <div tabindex="0" role="button" id="albums-sort" class="btn btn-sm btn-ghost gap-1">
          <.icon name="hero-arrows-up-down" class="size-4" /> {@sorts[@opts[:sort]]}
          <.icon name="hero-chevron-down-mini" class="size-4" />
        </div>
        <ul
          tabindex="0"
          class="dropdown-content menu z-30 mt-2 w-48 rounded-box border border-base-300 bg-base-200 p-2 shadow-lg"
        >
          <li :for={{sort, label} <- @sorts}>
            <.link
              id={"albums-sort-#{sort}"}
              patch={albums_path(@opts, @view, sort: sort)}
              class={@opts[:sort] == sort && "menu-active"}
            >
              {label}
            </.link>
          </li>
        </ul>
      </div>
      <.link
        id="albums-dir"
        patch={albums_path(@opts, @view, dir: flip(@opts[:dir]))}
        class="btn btn-sm btn-ghost btn-square"
        title={if @opts[:dir] == :asc, do: "Ascending", else: "Descending"}
      >
        <.icon
          name={if @opts[:dir] == :asc, do: "hero-arrow-up", else: "hero-arrow-down"}
          class="size-4"
        />
      </.link>

      <div class="hidden h-6 w-px bg-base-300 sm:block" />

      <span class="hidden text-xs font-semibold uppercase tracking-wider text-faint md:inline">
        Format
      </span>
      <.link
        :for={{family, label} <- @family_names}
        :if={@families[family] > 0}
        id={"albums-family-#{family}"}
        patch={albums_path(@opts, @view, family: if(@opts[:family] == family, do: nil, else: family))}
        aria-pressed={to_string(@opts[:family] == family)}
        title={if @opts[:family] == family, do: "Showing only #{label}: click to show all"}
        class={
          [
            "btn btn-xs gap-1.5 rounded-full transition",
            cond do
              @opts[:family] == family -> "btn-active ring-1 ring-base-content/30"
              # Another is on: these step back, still a click away.
              @opts[:family] -> "btn-ghost opacity-40 hover:opacity-100"
              true -> "btn-ghost"
            end
          ]
        }
      >
        <span class={["size-2 rounded-full", family_bg(family)]} /> {label}
        <span class="tabular-nums text-muted">{compact(@families[family])}</span>
        <%!-- Room for the × on every chip, so turning one on moves nothing. --%>
        <.icon
          name="hero-x-mark-mini"
          class={["-mr-1 size-3.5", @opts[:family] != family && "invisible"]}
        />
      </.link>

      <div :if={length(@roots) > 1} class="dropdown dropdown-end">
        <div tabindex="0" role="button" id="albums-root" class="btn btn-sm btn-ghost gap-1">
          <.icon name="hero-server-stack" class="size-4" />
          {root_name(@roots, @opts[:root])}
          <.icon name="hero-chevron-down-mini" class="size-4" />
        </div>
        <ul
          tabindex="0"
          class="dropdown-content menu z-30 mt-2 w-56 rounded-box border border-base-300 bg-base-200 p-2 shadow-lg"
        >
          <li>
            <.link patch={albums_path(@opts, @view, root: nil)}>
              All libraries
            </.link>
          </li>
          <li :for={root <- @roots}>
            <.link
              id={"albums-root-#{root.id}"}
              patch={albums_path(@opts, @view, root: root.id)}
            >
              {root.name}
            </.link>
          </li>
        </ul>
      </div>

      <div class="ml-auto flex items-center gap-1">
        <.smart_views views={@views} params={@current_params} error={@view_error} />
        <button
          :if={Cantella.Authorization.can?(@current_scope, :edit_library) and @total > 0}
          id="releases-select"
          phx-click="select-mode"
          class={["btn btn-sm gap-1", if(@selecting, do: "btn-active", else: "btn-ghost")]}
        >
          <.icon name="hero-check-circle" class="size-4" />
          <%!-- Both words share one cell, so the button keeps its width. --%>
          <span class="grid">
            <span class={["col-start-1 row-start-1", !@selecting && "invisible"]}>Done</span>
            <span class={["col-start-1 row-start-1", @selecting && "invisible"]}>Select</span>
          </span>
        </button>
        <div class="join">
          <.link
            id="albums-view-grid"
            patch={albums_path(@opts, @view, view: :grid)}
            class={["btn btn-sm join-item btn-square", @view == :grid && "btn-active"]}
            title="Grid"
          >
            <.icon name="hero-squares-2x2" class="size-4" />
          </.link>
          <.link
            id="albums-view-list"
            patch={albums_path(@opts, @view, view: :list)}
            class={["btn btn-sm join-item btn-square", @view == :list && "btn-active"]}
            title="List"
          >
            <.icon name="hero-list-bullet" class="size-4" />
          </.link>
        </div>
      </div>
    </div>
    """
  end

  attr :box_suggestions, :any, required: true
  attr :boxes, :any, required: true

  defp box_sets_found(assigns) do
    ~H"""
    <p :if={@box_suggestions > 0} id="albums-box-suggestions" class="alert text-sm">
      <.icon name="hero-archive-box" class="size-5" />
      {ngettext(
        "1 folder looks like a box set.",
        "%{count} folders look like box sets.",
        @box_suggestions
      )}
      <.link navigate={~p"/box-sets"} class="btn btn-xs btn-primary">Look at them</.link>
    </p>
    <section :if={@boxes != []} id="albums-box-sets" class="space-y-2">
      <h2 class="font-semibold">
        <.link navigate={~p"/box-sets"} class="link-hover">Box sets</.link>
      </h2>
      <.box_set :for={box <- @boxes} box={box} />
    </section>
    """
  end

  attr :total, :any, required: true
  attr :opts, :any, required: true
  attr :view, :any, required: true
  attr :entries, :any, required: true
  attr :selecting, :any, required: true
  attr :selected, :any, required: true
  attr :letters, :any, required: true
  attr :states, :map, default: %{}

  defp album_results(assigns) do
    ~H"""
    <.empty :if={@total == 0 and !filtering?(@opts)} id="releases-empty">
      No albums yet. They're built from your files' tags after each Scan.
    </.empty>
    <.empty :if={@total == 0 and filtering?(@opts)} id="albums-none">
      No albums match. <.link patch={~p"/releases"} class="link">Show them all</.link>
    </.empty>

    <div class="flex gap-4">
      <div class="min-w-0 flex-1">
        <div
          :if={@view == :grid}
          id="releases"
          class="grid grid-cols-2 gap-x-4 gap-y-6 sm:grid-cols-3 md:grid-cols-4 xl:grid-cols-6 2xl:grid-cols-7"
        >
          <div
            :for={{entry, i} <- Enum.with_index(@entries)}
            id={letter_anchor(@entries, i)}
            class="animate-rise relative min-w-0 scroll-mt-24"
            style={"--i: #{rem(i, 24)}"}
          >
            <.release_group_card entry={entry} states={@states} />
            <.select_box :if={@selecting} entry={entry} selected={@selected} />
          </div>
        </div>

        <ul :if={@view == :list} id="releases" class="row-list">
          <li
            :for={{entry, i} <- Enum.with_index(@entries)}
            id={letter_anchor(@entries, i)}
            class="relative flex items-center gap-3 px-3 py-2 scroll-mt-24"
          >
            <.album_row entry={entry} states={@states} />
            <.select_box :if={@selecting} entry={entry} selected={@selected} list />
          </li>
        </ul>

        <div
          :if={length(@entries) < @total}
          id="albums-more"
          phx-hook=".LoadMore"
          data-count={length(@entries)}
          class="py-8 text-center text-sm text-muted"
        >
          <span class="loading loading-dots loading-sm" />
        </div>
      </div>

      <nav
        :if={@letters != []}
        id="albums-rail"
        phx-hook=".ScrollTo"
        aria-label="Jump to a letter"
        class="sticky top-24 hidden h-fit flex-col items-center gap-0.5 rounded-full border border-base-300 bg-base-200/70 px-1 py-2 text-[11px] font-semibold text-muted md:flex"
      >
        <button
          :for={letter <- @letters}
          type="button"
          phx-click="jump"
          phx-value-letter={letter}
          class="grid size-5 place-items-center rounded-full hover:bg-primary hover:text-primary-content"
        >
          {letter}
        </button>
      </nav>
    </div>
    """
  end
end
