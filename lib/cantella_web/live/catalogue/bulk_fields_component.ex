defmodule CantellaWeb.Catalogue.BulkFieldsComponent do
  @moduledoc """
  The fields of an Artist, album or Release (`Tagging.BulkFields`) that
  need a fix, one line each, with every value their files hold. Each line
  opens and closes on its own chevron, any number at once; open, it holds
  the fix: the best value already chosen and previewed (the sources'
  value, else the one most files hold), the other choices, and Write. A
  field being written shows its progress, read from the database so it
  holds across reloads, and can't be fixed again until it's done.
  """
  use CantellaWeb, :live_component

  alias Cantella.Authorization
  alias Cantella.Tagging.{BulkFields, Fields}

  @impl true
  def mount(socket), do: {:ok, assign(socket, rows: :loading, open: %{})}

  @impl true
  def update(%{refresh: true}, socket), do: {:ok, load(socket)}

  # Rows already read (by Issues) are shown as they are; otherwise the
  # component reads them itself.
  def update(%{rows: rows} = assigns, socket) when is_list(rows) do
    socket = assign(socket, Map.delete(assigns, :rows))

    socket =
      if socket.assigns[:given_rows] != rows,
        do: assign(socket, rows: rows, given_rows: rows, loaded_for: socket.assigns.subject),
        else: socket

    {:ok, assign(socket, :can_edit, Authorization.can?(socket.assigns.scope, :edit_library))}
  end

  def update(assigns, socket) do
    socket = assign(socket, assigns)

    socket =
      if socket.assigns[:loaded_for] != socket.assigns.subject,
        do: socket |> assign(:loaded_for, socket.assigns.subject) |> load(),
        else: socket

    {:ok, assign(socket, :can_edit, Authorization.can?(socket.assigns.scope, :edit_library))}
  end

  defp load(socket) do
    %{scope: scope, subject: subject} = socket.assigns
    start_async(socket, :rows, fn -> BulkFields.read(scope, subject) end)
  end

  @impl true
  def handle_async(:rows, {:ok, {:ok, rows}}, socket) do
    # Keep looking while anything is being written.
    if Enum.any?(rows, & &1.writing),
      do:
        send_update_after(
          self(),
          __MODULE__,
          %{id: socket.assigns.id, refresh: true},
          # How often a field being written looks again.
          Application.get_env(:cantella, :bulk_fields_refresh_ms, 1_000)
        )

    {:noreply, assign(socket, :rows, rows)}
  end

  def handle_async(:rows, _failed, socket), do: {:noreply, assign(socket, :rows, :failed)}

  @impl true
  # Opening a line chooses and previews the best value; closing forgets it.
  def handle_event("toggle", %{"field" => field}, socket) do
    if Map.has_key?(socket.assigns.open, field) do
      {:noreply, assign(socket, :open, Map.delete(socket.assigns.open, field))}
    else
      row = Enum.find(socket.assigns.rows, &(to_string(&1.field) == field))
      best = row && List.first(choices(row))
      form = preview(socket, field, %{choice: best || "__other", other: ""}, best)
      {:noreply, assign(socket, :open, Map.put(socket.assigns.open, field, form))}
    end
  end

  # Every line that needs a fix opens on its best value, to look over and
  # write together.
  def handle_event("open-all", _params, socket) do
    open =
      for row <- socket.assigns.rows, row.needs_fix?, !row.writing, into: %{} do
        field = to_string(row.field)
        best = List.first(choices(row))
        {field, preview(socket, field, %{choice: best || "__other", other: ""}, best)}
      end

    {:noreply, assign(socket, :open, Map.merge(socket.assigns.open, open))}
  end

  def handle_event("close-all", _params, socket), do: {:noreply, assign(socket, :open, %{})}

  # Writes every open line that has something to write: one pass over
  # the files, each written once for all of its fields.
  def handle_event("write-all", _params, socket) do
    %{scope: scope, subject: subject, open: open} = socket.assigns

    forms = for {field, form} <- open, writable?(form), do: {field, form}
    fixes = for {_field, %{plan: plan}} <- forms, do: {plan.field, plan.value}

    with [_ | _] <- fixes,
         {:ok, plan} <- BulkFields.plan_many(scope, subject, fixes),
         {:ok, _change} <- BulkFields.create_many(scope, subject, plan) do
      # The page's other lists may show these fields too.
      send(self(), :issues_changed)
      {:noreply, socket |> assign(:open, Map.drop(open, Enum.map(forms, &elem(&1, 0)))) |> load()}
    else
      _ ->
        open =
          Map.new(open, fn {field, form} ->
            {field,
             if(writable?(form), do: %{form | error: "That couldn't be written."}, else: form)}
          end)

        {:noreply, assign(socket, :open, open)}
    end
  end

  def handle_event("choose", %{"field" => field} = params, socket) do
    choice = params["choice"]
    other = params["other"] || ""
    value = if choice in [nil, "", "__other"], do: other, else: choice
    form = preview(socket, field, %{choice: choice, other: other}, value)
    {:noreply, assign(socket, :open, Map.put(socket.assigns.open, field, form))}
  end

  def handle_event("write", %{"field" => field}, socket) do
    %{scope: scope, subject: subject, open: open} = socket.assigns

    case open[field] do
      %{plan: %{} = plan} = form ->
        case BulkFields.create(scope, subject, plan) do
          {:ok, _change} ->
            # The page's other lists may show this field too.
            send(self(), :issues_changed)
            {:noreply, socket |> assign(:open, Map.delete(open, field)) |> load()}

          {:error, _} ->
            form = %{form | error: "That couldn't be written."}
            {:noreply, assign(socket, :open, Map.put(open, field, form))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  # A line's form, with what writing its value would do.
  defp preview(_socket, _field, form, nil), do: Map.merge(form, %{plan: nil, error: nil})

  defp preview(socket, field, form, value) do
    case BulkFields.plan(socket.assigns.scope, socket.assigns.subject, field_atom(field), value) do
      {:ok, plan} -> Map.merge(form, %{plan: plan, error: nil})
      {:error, :empty} -> Map.merge(form, %{plan: nil, error: nil})
      {:error, reason} -> Map.merge(form, %{plan: nil, error: error_text(reason)})
    end
  end

  defp field_atom(field) do
    Enum.find(
      BulkFields.fields(:release) ++ BulkFields.fields(:artist) ++ BulkFields.fields(:album),
      &(to_string(&1) == field)
    )
  end

  defp error_text(:unchanged), do: "Every file already has that value."
  defp error_text(:unauthorized), do: "Only Editors can fix tags."
  defp error_text(_), do: "That can't be fixed here."

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} class="space-y-2">
      <div :if={@title} class="flex items-baseline gap-2">
        <h2 class="font-semibold">{@title}</h2>
        <span :if={is_list(@rows)} class="text-sm text-muted">
          {ngettext("1 field to fix", "%{count} fields to fix", Enum.count(@rows, & &1.needs_fix?))}
        </span>
      </div>

      <p :if={@rows == :loading} id={"#{@id}-loading"} class="text-sm text-muted">
        <.icon name="hero-arrow-path" class="size-4 motion-safe:animate-spin" /> Reading the tags…
      </p>
      <p :if={@rows == :failed} class="text-sm text-error">Couldn't read the tags.</p>

      <div
        :if={is_list(@rows) and @can_edit and Enum.count(@rows, &(&1.needs_fix? and !&1.writing)) > 1}
        id={"#{@id}-all"}
        class="flex flex-wrap items-center gap-3 text-sm"
      >
        <button
          :if={Enum.count(@open, fn {_f, form} -> writable?(form) end) < 2}
          id={"#{@id}-open-all"}
          type="button"
          phx-click="open-all"
          phx-target={@myself}
          class="btn btn-sm btn-primary"
        >
          Fix all {Enum.count(@rows, &(&1.needs_fix? and !&1.writing))} with the best values
        </button>
        <button
          :if={Enum.count(@open, fn {_f, form} -> writable?(form) end) >= 2}
          id={"#{@id}-write-all"}
          type="button"
          phx-click="write-all"
          phx-target={@myself}
          class="btn btn-sm btn-primary"
        >
          Write all {Enum.count(@open, fn {_f, form} -> writable?(form) end)} fields
        </button>
        <button
          :if={@open != %{}}
          id={"#{@id}-close-all"}
          type="button"
          phx-click="close-all"
          phx-target={@myself}
          class="btn btn-sm btn-ghost"
        >
          Close all
        </button>
        <span id={"#{@id}-all-says"} class="text-muted">{all_says(@open)}</span>
      </div>

      <ul :if={is_list(@rows)} class="row-list text-sm">
        <li
          :for={row <- @rows}
          :if={row.needs_fix? or @show_ok or row.writing}
          id={"#{@id}-#{row.field}"}
          data-needs-fix={to_string(row.needs_fix?)}
          data-writing={to_string(row.writing != nil)}
          data-open={to_string(open?(@open, row))}
          class="px-2 py-1.5"
        >
          <div class="flex min-h-8 items-center gap-2">
            <button
              :if={@can_edit and !row.writing}
              id={"#{@id}-#{row.field}-toggle"}
              type="button"
              phx-click="toggle"
              phx-value-field={row.field}
              phx-target={@myself}
              aria-expanded={to_string(open?(@open, row))}
              aria-controls={"#{@id}-#{row.field}-form"}
              title={if open?(@open, row), do: "Close", else: "Fix this"}
              class="btn btn-ghost btn-xs btn-square shrink-0 text-faint hover:bg-transparent hover:text-base-content"
            >
              <.icon
                name="hero-chevron-right-mini"
                class={["size-4 transition-transform duration-150", open?(@open, row) && "rotate-90"]}
              />
            </button>
            <.icon
              :if={!@can_edit or row.writing}
              name={status_icon(row)}
              class={["size-4 shrink-0", status_class(row)]}
            />
            <span class="w-40 shrink-0 truncate capitalize text-subtle" title={row.label}>
              {row.label}
            </span>
            <span class="flex min-w-0 flex-1 flex-wrap items-baseline gap-x-2 gap-y-0.5">
              <span :for={v <- Enum.take(row.values, 3)} data-value={v.value || ""}>
                <span class={if v.value, do: "font-medium", else: "italic text-warning"}>
                  {v.value || "nothing"}
                </span>
                <span class="text-xs text-muted">
                  · {ngettext("1 file", "%{count} files", v.files)}
                </span>
              </span>
              <span :if={length(row.values) > 3} class="text-xs text-muted">
                +{length(row.values) - 3} more
              </span>
              <span :if={differing_sources(row) != []} class="truncate text-xs text-info">
                sources: {Enum.map_join(differing_sources(row), " · ", & &1.value)}
              </span>
            </span>
            <span
              :if={row.writing}
              id={"#{@id}-#{row.field}-writing"}
              class="flex shrink-0 items-center gap-2 text-xs text-muted"
            >
              <progress
                class="progress progress-primary w-20"
                value={row.writing.done}
                max={row.writing.total}
              /> Writing {row.writing.done} of {row.writing.total}
            </span>
          </div>

          <.form
            :if={open?(@open, row) and !row.writing}
            for={%{}}
            id={"#{@id}-#{row.field}-form"}
            phx-change="choose"
            phx-submit="write"
            phx-target={@myself}
            class="mt-1.5 space-y-2 pb-1 pl-8"
          >
            <input type="hidden" name="field" value={row.field} />
            <div class="flex flex-wrap items-center gap-x-3 gap-y-1">
              <label :for={value <- choices(row)} class="flex cursor-pointer items-center gap-1.5">
                <input
                  type="radio"
                  name="choice"
                  value={value}
                  checked={@open[to_string(row.field)].choice == value}
                  class="radio radio-xs"
                />
                <span>{value}</span>
              </label>
              <label class="flex items-center gap-1.5">
                <input
                  type="radio"
                  name="choice"
                  value="__other"
                  checked={@open[to_string(row.field)].choice == "__other"}
                  class="radio radio-xs"
                />
                <input
                  type="text"
                  name="other"
                  value={@open[to_string(row.field)].other}
                  placeholder="Other…"
                  phx-debounce="300"
                  class="input input-xs w-48"
                />
              </label>
            </div>

            <.what_changes id={"#{@id}-#{row.field}"} row={row} form={@open[to_string(row.field)]} />
            <.write_bar id={"#{@id}-#{row.field}"} form={@open[to_string(row.field)]} />
          </.form>
        </li>
      </ul>

      <p
        :if={
          @title != nil and is_list(@rows) and @rows != [] and
            not Enum.any?(@rows, &(&1.needs_fix? or &1.writing))
        }
        id={"#{@id}-all-ok"}
        class="text-sm text-muted"
      >
        <.icon name="hero-check-circle" class="size-4 text-success" />
        Every file agrees on these fields.
      </p>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true
  attr :form, :map, required: true

  # In plain words: which files get filled in, which have a value replaced,
  # and which already have it.
  defp what_changes(%{form: %{plan: nil}} = assigns), do: ~H""

  defp what_changes(assigns) do
    %{plan: plan} = assigns.form
    {filled, replaced} = split_changes(plan)
    already = Enum.find_value(assigns.row.values, 0, &(&1.value == shown_value(plan) && &1.files))

    assigns =
      assign(assigns,
        value: Fields.shown(plan.field, plan.value),
        filled: length(filled),
        replaced: replaced,
        already: already
      )

    ~H"""
    <p id={"#{@id}-what"} class="text-sm">
      <span :if={@filled > 0}>
        Fills in {ngettext("the 1 file", "the %{count} files", @filled)} that {ngettext(
          "has",
          "have",
          @filled
        )} nothing, with <strong>{@value}</strong>.
      </span>
      <span :for={{old, n} <- @replaced} class="text-warning">
        Changes {ngettext("1 file", "%{count} files", n)} from “{old}” to “{@value}”.
      </span>
      <span :if={@already > 0} class="text-muted">
        {ngettext("1 file already says", "%{count} files already say", @already)} that, so {ngettext(
          "it isn't",
          "they aren't",
          @already
        )} touched.
      </span>
    </p>
    """
  end

  defp shown_value(plan), do: Fields.shown(plan.field, plan.value)

  # {entries with nothing now, [{old value, count}] of those being replaced}
  defp split_changes(plan) do
    {empty, differing} =
      Enum.split_with(plan.files ++ plan.unwritable, fn entry ->
        case entry.fields[plan.field] do
          {old, _new} -> Fields.shown(plan.field, old) in [nil, ""]
          _ -> true
        end
      end)

    replaced =
      differing
      |> Enum.frequencies_by(fn entry ->
        {old, _} = entry.fields[plan.field]
        Fields.shown(plan.field, old)
      end)
      |> Enum.sort_by(&elem(&1, 1), :desc)

    {empty, replaced}
  end

  # Write, what it would do, and every file's old → new a click away.
  defp write_bar(assigns) do
    ~H"""
    <div class="flex flex-wrap items-center gap-x-3 gap-y-1">
      <button
        type="submit"
        id={"#{@id}-write"}
        disabled={is_nil(@form.plan) or @form.plan.files == []}
        class="btn btn-xs btn-primary"
      >
        {if @form.plan,
          do: ngettext("Write 1 file", "Write %{count} files", length(@form.plan.files)),
          else: "Write"}
      </button>
      <span :if={@form.error} class="text-xs text-error">{@form.error}</span>
      <span
        :if={@form.plan && (@form.plan.unwritable != [] or @form.plan.notices != [])}
        class="text-xs text-warning"
      >
        {Enum.join(
          @form.plan.notices ++
            if(@form.plan.unwritable == [],
              do: [],
              else: ["#{length(@form.plan.unwritable)} can't be written now"]
            ),
          " · "
        )}
      </span>
      <details :if={@form.plan} id={"#{@id}-preview"} class="text-xs">
        <summary class="cursor-pointer text-subtle">Show the files</summary>
        <ul class="mt-1 max-h-48 space-y-0.5 overflow-y-auto">
          <li
            :for={entry <- @form.plan.files ++ @form.plan.unwritable}
            class="font-mono"
            data-file={entry.file.id}
          >
            {entry.file.relative_path}:
            <span class="text-muted">{preview_old(entry, @form.plan.field)}</span>
            → {Fields.shown(@form.plan.field, @form.plan.value)}
            <span :if={entry[:reason]} class="font-sans text-warning">· {entry.reason}</span>
          </li>
        </ul>
      </details>
    </div>
    """
  end

  # What writing every open line would do, in a sentence.
  defp all_says(open) do
    plans = for {_f, %{plan: %{files: [_ | _]} = plan}} <- open, do: plan

    case plans do
      [] ->
        "Each line opens on its best choice. Look it over, or change it."

      plans ->
        replaced =
          plans
          |> Enum.map(fn plan ->
            plan |> split_changes() |> elem(1) |> Enum.map(&elem(&1, 1)) |> Enum.sum()
          end)
          |> Enum.sum()

        tail =
          if replaced == 0,
            do: "Nothing that's already filled in is changed.",
            else:
              ngettext(
                "1 value that's already there is replaced; it's marked below.",
                "%{count} values that are already there are replaced; they're marked below.",
                replaced
              )

        "Fills in #{length(plans)} tags where files have none. #{tail}"
    end
  end

  defp writable?(%{plan: %{files: [_ | _]}}), do: true
  defp writable?(_form), do: false

  defp open?(open, row), do: Map.has_key?(open, to_string(row.field))

  defp status_icon(%{writing: %{}}), do: "hero-arrow-path"
  defp status_icon(%{needs_fix?: true}), do: "hero-exclamation-triangle-mini"
  defp status_icon(_row), do: "hero-check-circle-mini"

  defp status_class(%{writing: %{}}), do: "text-primary motion-safe:animate-spin"
  defp status_class(%{needs_fix?: true}), do: "text-warning"
  defp status_class(_row), do: "text-success"

  # Only what the sources say that the files don't already hold.
  defp differing_sources(row) do
    ours = MapSet.new(row.values, & &1.value)
    Enum.reject(row.sources, &MapSet.member?(ours, &1.value))
  end

  defp preview_old(entry, field) do
    case entry.fields[field] do
      {old, _new} -> Fields.shown(field, old) || "empty"
      _ -> "empty"
    end
  end

  # Best first: the sources' value (most Releases), then the files' own
  # (most files).
  defp choices(row) do
    (Enum.map(row.sources, & &1.value) ++ Enum.map(row.values, & &1.value))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end
end
