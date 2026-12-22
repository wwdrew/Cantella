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
         details: %{},
         busy: %{},
         rename_progress: nil,
         looks: 0,
         errors: %{},
         # With `show`, the one kind (or :fields) drawn, its page listing them.
         show: nil,
         shown: nil
       )}

  @impl true
  def update(%{look_again: true}, socket), do: {:ok, look_again(socket)}

  # The Cover chooser inside the artwork line is done: close the line, and
  # show the write running if one was approved.
  def update(%{cover_closed: {how, _message}}, socket) do
    socket = assign(socket, :open, MapSet.delete(socket.assigns.open, :artwork))
    {:ok, if(how == :written, do: started(socket, :artwork), else: socket)}
  end

  def update(assigns, socket) do
    socket = socket |> assign(assigns) |> assign_new(:header, fn -> true end)

    socket =
      assign(socket, :can_edit, Cantella.Authorization.can?(socket.assigns.scope, :edit_library))

    {:ok, open_shown(socket)}
  end

  defp open_shown(%{assigns: %{show: show, shown: show}} = socket), do: socket

  defp open_shown(%{assigns: %{show: show}} = socket),
    do: socket |> assign(:shown, show) |> open_kind(show)

  defp look_again(socket) do
    %{scope: scope, entry: %{release: release}} = socket.assigns
    start_async(socket, :entry, fn -> Issues.by_release(scope, [release.id]) end)
  end

  @impl true
  def handle_async(:entry, {:ok, {:ok, entries}}, socket) do
    entry =
      case entries do
        [entry] -> entry
        [] -> Map.merge(socket.assigns.entry, %{fields: [], problems: [], stage: nil})
      end

    counts = Map.new(entry.problems, &{&1.kind, &1.count})
    # A fix is done once its problem has gone or changed.
    busy = Map.filter(socket.assigns.busy, fn {kind, count} -> counts[kind] == count end)
    looks = socket.assigns.looks + 1

    if busy != %{} and looks < @max_looks, do: schedule(socket)

    before = Map.new(socket.assigns.entry.problems, &{&1.kind, &1.count})

    socket =
      assign(socket,
        entry: entry,
        busy: if(looks < @max_looks, do: busy, else: %{}),
        rename_progress: rename_progress(socket, busy),
        looks: looks
      )

    # The page's list is out of date too.
    if socket.assigns.show && counts != before, do: send(self(), :issues_changed)

    socket =
      if socket.assigns.show && socket.assigns.busy == %{},
        do: open_kind(socket, socket.assigns.show),
        else: socket

    {:noreply, socket}
  end

  def handle_async(:entry, _failed, socket), do: {:noreply, socket}

  # How far a rename has got, while one is being carried out.
  defp rename_progress(socket, busy) do
    if Map.has_key?(busy, :file_names),
      do: Cantella.Renaming.progress(socket.assigns.entry.release.id)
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
      rename_progress: if(kind == :file_names, do: %{done: 0, total: count}),
      busy: Map.put(socket.assigns.busy, kind, count),
      looks: 0,
      open: MapSet.delete(socket.assigns.open, kind),
      errors: Map.delete(socket.assigns.errors, kind)
    )
  end

  defp open_kind(socket, :fields), do: socket

  defp open_kind(socket, kind) do
    socket = assign(socket, :open, MapSet.put(socket.assigns.open, kind))

    cond do
      kind in IssueFixes.kinds() and socket.assigns.can_edit ->
        %{scope: scope, entry: %{release: release}} = socket.assigns
        detail = IssueFixes.load(kind, scope, release)
        assign(socket, :details, Map.put(socket.assigns.details, kind, detail))

      kind == :file_names and socket.assigns.can_edit ->
        pattern = socket.assigns.entry.release.naming_pattern || ""
        socket |> assign(pattern: pattern, advanced: false) |> plan_rename()

      true ->
        socket
    end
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

      true ->
        {:noreply, open_kind(socket, kind)}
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

  attr :id, :string, required: true
  attr :entry, :map, required: true

  # Where the Release is: each Stage done, to do now, or waiting.
  defp stage_strip(assigns) do
    %{entry: entry} = assigns
    current = entry[:stage]
    order = Map.new(Enum.with_index(Issues.stages()))

    to_do =
      Enum.frequencies_by(entry.problems, &(&1[:stage] || :tags))
      |> Map.update(:tags, length(entry.fields), &(&1 + length(entry.fields)))

    stages =
      for stage <- Issues.stages() do
        count = Map.get(to_do, stage, 0)

        state =
          cond do
            count == 0 -> :done
            current == nil or stage == current -> :now
            order[stage] > order[current] -> :waits
            true -> :now
          end

        %{stage: stage, count: count, state: state}
      end

    assigns = assign(assigns, stages: stages, current: current)

    ~H"""
    <ol id={@id} class="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs">
      <li
        :for={s <- @stages}
        id={"#{@id}-#{s.stage}"}
        data-state={s.state}
        class={[
          "flex items-center gap-1",
          s.state == :now && "font-semibold",
          s.state == :waits && "text-faint",
          s.state == :done && "text-success"
        ]}
      >
        <.icon :if={s.state == :done} name="hero-check-circle-mini" class="size-4" />
        {Issues.stage_name(s.stage)}<span :if={s.state == :now}>: {s.count} to do</span>
        <span :if={s.state == :waits}>
          : waits for {String.downcase(Issues.stage_name(@current))}
        </span>
      </li>
    </ol>
    """
  end

  @impl true
  def render(%{show: :fields} = assigns) do
    ~H"""
    <article id={@id}>
      <.live_component
        module={CantellaWeb.Catalogue.BulkFieldsComponent}
        id={"#{@id}-fields"}
        title={nil}
        scope={@scope}
        subject={{:release, @entry.release.id}}
        rows={@entry.fields}
        show_ok={false}
      />
    </article>
    """
  end

  def render(%{show: kind} = assigns) when kind != nil do
    assigns = assign(assigns, release: assigns.entry.release, kind: kind)

    ~H"""
    <article id={@id}>
      <div id={"#{@id}-#{@kind}"} data-kind={@kind} class="space-y-2 text-sm">
        <p :if={@busy[@kind]} id={"#{@id}-#{@kind}-busy"} class="flex items-center gap-2 text-muted">
          <.icon name="hero-arrow-path" class="size-4 text-primary motion-safe:animate-spin" />
          {busy_text(@kind)}
          <.rename_bar
            :if={@kind == :file_names}
            id={"#{@id}-rename-progress"}
            progress={@rename_progress}
          />
        </p>
        <div :if={!@busy[@kind]} id={"#{@id}-#{@kind}-body"} class="space-y-2">
          <.problem_body
            kind={@kind}
            id={@id}
            release={@release}
            rename={@rename}
            pattern={@pattern}
            advanced={@advanced}
            rename_error={@rename_error}
            detail={@details[@kind]}
            scope={@scope}
            can_edit={@can_edit}
            myself={@myself}
          />
          <p :if={@errors[@kind]} class="text-error">{@errors[@kind]}</p>
        </div>
      </div>
    </article>
    """
  end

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

      <.stage_strip
        :if={@entry.fields != [] or @entry.problems != []}
        id={"#{@id}-stages"}
        entry={@entry}
      />

      <ul :if={@entry.problems != []} class="row-list text-sm">
        <li
          :for={problem <- @entry.problems}
          id={"#{@id}-#{problem.kind}"}
          data-kind={problem.kind}
          data-stage={problem[:stage]}
          data-open={to_string(MapSet.member?(@open, problem.kind))}
          class={["px-2 py-1.5", problem[:waits_for] && "opacity-60"]}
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
              <span
                :if={problem[:waits_for]}
                id={"#{@id}-#{problem.kind}-waits"}
                class="ml-1 text-xs text-faint"
              >
                · waits for {String.downcase(Issues.stage_name(problem.waits_for))} first
              </span>
            </span>
            <span
              :if={@busy[problem.kind]}
              id={"#{@id}-#{problem.kind}-busy"}
              class="text-xs text-muted"
            >
              {busy_text(problem.kind)}
              <.rename_bar
                :if={problem.kind == :file_names}
                id={"#{@id}-rename-progress"}
                progress={@rename_progress}
              />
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
              detail={@details[problem.kind]}
              scope={@scope}
              can_edit={@can_edit}
              myself={@myself}
            />
            <p :if={@errors[problem.kind]} class="text-error">{@errors[problem.kind]}</p>
          </div>
        </li>
      </ul>
    </article>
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
    {"catalognumber", "Catalogue number"},
    {"releasetype", "Album, EP, single and so on"},
    {"_verified", "1 if it has a rip log"}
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
  attr :detail, :any, default: nil
  attr :can_edit, :boolean, required: true
  attr :myself, :any, required: true
  attr :scope, :map, default: nil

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

  defp problem_body(%{kind: :title_clash} = assigns) do
    assigns =
      assign(assigns, :clashes, Cantella.Catalogue.TitleClash.for_release(assigns.release.id))

    ~H"""
    <div id={"#{@id}-title-clash"} class="space-y-1">
      <p class="text-subtle">
        The title tag says one song and the file name another, so one of them is wrong. Cantella
        reads the tag, so the track shows under that title and the real one can look missing.
      </p>
      <ul class="space-y-1">
        <li :for={c <- @clashes} class="text-xs">
          <span class="text-muted">Tag:</span> {c.title}
          <span class="text-muted">· File name:</span> {c.name}
        </li>
      </ul>
      <.link :if={@can_edit} navigate={~p"/releases/#{@release.id}?tab=metadata"} class="btn btn-xs">
        Open the tag suggestions
      </.link>
    </div>
    """
  end

  defp problem_body(%{kind: :unnameable} = assigns) do
    ~H"""
    <div id={"#{@id}-unnameable-why"} class="space-y-1">
      <p class="text-subtle">
        These files have their track number only in their file name, so renaming them now would
        lose it. Write the track numbers into their tags first: the Metadata tab has them
        suggested from Discogs or MusicBrainz. Then they can be named.
      </p>
      <.link :if={@can_edit} navigate={~p"/releases/#{@release.id}?tab=metadata"} class="btn btn-xs">
        Open the tag suggestions
      </.link>
    </div>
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
    <.live_component
      module={CantellaWeb.Catalogue.CoverComponent}
      id={"#{@id}-cover"}
      scope={@scope}
      release_id={@release.id}
      notify={{CantellaWeb.Catalogue.ReleaseIssuesComponent, @id}}
      embedded
      search
    />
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
              :missing_tracks,
              :duplicates,
              :disc_image,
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

  attr :id, :string, required: true
  attr :progress, :map, default: nil

  # "120 of 331" and a bar, while files are being renamed.
  defp rename_bar(%{progress: %{total: total}} = assigns) when total > 0 do
    ~H"""
    <span id={@id} class="inline-flex items-center gap-2">
      <progress class="progress progress-primary w-24" value={@progress.done} max={@progress.total} />
      {@progress.done} of {@progress.total}
    </span>
    """
  end

  defp rename_bar(assigns), do: ~H""

  defp busy_text(:disc_image), do: "Splitting into tracks…"
  defp busy_text(:artwork), do: "Writing the cover…"
  defp busy_text(:file_names), do: "Renaming…"
  defp busy_text(:replaygain), do: "Writing ReplayGain…"
  defp busy_text(_), do: "Writing…"
end
