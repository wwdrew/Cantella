defmodule CantellaWeb.Catalogue.BulkFieldsComponent do
  @moduledoc """
  The fields of an Artist, album or Release (`Tagging.BulkFields`), with
  every value their files hold, and a fix that sets one value on all of
  them at once, all inside the field's own row: pick a value found, the
  sources' one, or type another, and the row shows at once how many files
  change (and which, a click away); Write sets it. The same at every level.
  """
  use CantellaWeb, :live_component

  alias Cantella.Authorization
  alias Cantella.Tagging.{BulkFields, Fields}

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket,
       rows: :loading,
       fixing: nil,
       choice: nil,
       other: "",
       plan: nil,
       error: nil,
       notice: nil
     )}
  end

  @impl true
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
  def handle_async(:rows, {:ok, {:ok, rows}}, socket), do: {:noreply, assign(socket, :rows, rows)}
  def handle_async(:rows, _failed, socket), do: {:noreply, assign(socket, :rows, :failed)}

  @impl true
  def handle_event("fix", %{"field" => field}, socket) do
    {:noreply,
     assign(socket, fixing: field, choice: nil, other: "", plan: nil, error: nil, notice: nil)}
  end

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, fixing: nil, plan: nil, error: nil)}

  # Choosing or typing a value previews it in the row straight away.
  def handle_event("choose", %{"field" => field} = params, socket) do
    choice = params["choice"]
    other = params["other"] || ""
    value = if choice in [nil, "", "__other"], do: other, else: choice
    socket = assign(socket, choice: choice, other: other)

    case BulkFields.plan(socket.assigns.scope, socket.assigns.subject, field_atom(field), value) do
      {:ok, plan} -> {:noreply, assign(socket, plan: plan, error: nil)}
      {:error, :empty} -> {:noreply, assign(socket, plan: nil, error: nil)}
      {:error, reason} -> {:noreply, assign(socket, plan: nil, error: error_text(reason))}
    end
  end

  def handle_event("write", _params, %{assigns: %{plan: nil}} = socket),
    do: {:noreply, assign(socket, error: "Choose or type a value first.")}

  def handle_event("write", _params, socket) do
    %{scope: scope, subject: subject, plan: plan} = socket.assigns

    case BulkFields.create(scope, subject, plan) do
      {:ok, _change} ->
        notice =
          "#{String.capitalize(Fields.label(plan.field))} set to " <>
            "#{Fields.shown(plan.field, plan.value)}: " <>
            ngettext("writing 1 file.", "writing %{count} files.", length(plan.files))

        {:noreply,
         socket
         |> assign(fixing: nil, plan: nil, error: nil, notice: notice)
         |> load()}

      {:error, _} ->
        {:noreply, assign(socket, error: "That couldn't be written.")}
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
    <section id={@id} class="space-y-3">
      <div class="flex items-baseline gap-2">
        <h2 class="font-semibold">{@title}</h2>
        <span :if={is_list(@rows)} class="text-sm text-muted">
          {ngettext("1 field to fix", "%{count} fields to fix", Enum.count(@rows, & &1.needs_fix?))}
        </span>
      </div>

      <p :if={@notice} id={"#{@id}-notice"} class="text-sm text-success">
        <.icon name="hero-check-circle" class="size-4" /> {@notice}
        <.link navigate={~p"/tags/history"} class="link">Undo from Tag History</.link>
      </p>

      <p :if={@rows == :loading} id={"#{@id}-loading"} class="text-sm text-muted">
        <.icon name="hero-arrow-path" class="size-4 motion-safe:animate-spin" /> Reading the tags…
      </p>
      <p :if={@rows == :failed} class="text-sm text-error">Couldn't read the tags.</p>

      <ul :if={is_list(@rows)} class="space-y-2">
        <li
          :for={row <- @rows}
          :if={row.needs_fix? or @show_ok}
          id={"#{@id}-#{row.field}"}
          data-needs-fix={to_string(row.needs_fix?)}
          class={[
            "panel space-y-2",
            !row.needs_fix? && @fixing != to_string(row.field) && "opacity-70"
          ]}
        >
          <div class="flex items-start gap-3">
            <.icon
              name={if row.needs_fix?, do: "hero-exclamation-triangle", else: "hero-check-circle"}
              class={[
                "mt-0.5 size-5 shrink-0",
                if(row.needs_fix?, do: "text-warning", else: "text-success")
              ]}
            />
            <div class="min-w-0 flex-1 space-y-1">
              <p class="font-medium capitalize">{row.label}</p>
              <ul class="flex flex-wrap gap-1.5 text-sm">
                <li
                  :for={v <- row.values}
                  class={[
                    "badge badge-lg gap-1",
                    if(v.value, do: "badge-ghost", else: "badge-warning badge-outline")
                  ]}
                  data-value={v.value || ""}
                >
                  <span class={!v.value && "italic"}>{v.value || "empty"}</span>
                  <span class="text-xs text-muted">
                    ×{v.files}{if v.releases > 1, do: " in #{v.releases} Releases"}
                  </span>
                </li>
              </ul>
              <p :if={row.sources != []} class="text-sm text-subtle">
                Sources say:
                <span :for={{s, i} <- Enum.with_index(row.sources)}>
                  {if i > 0, do: " · "}<span class="font-medium">{s.value}</span>
                  <span class="text-xs text-muted">
                    ({ngettext("1 Release", "%{count} Releases", s.releases)})
                  </span>
                </span>
              </p>
            </div>
            <button
              :if={@can_edit and @fixing != to_string(row.field)}
              id={"#{@id}-#{row.field}-fix"}
              phx-click="fix"
              phx-value-field={row.field}
              phx-target={@myself}
              class="btn btn-sm"
            >
              Fix…
            </button>
          </div>

          <.form
            :if={@fixing == to_string(row.field)}
            for={%{}}
            id={"#{@id}-#{row.field}-form"}
            phx-change="choose"
            phx-submit="write"
            phx-target={@myself}
            class="space-y-3 pl-8"
          >
            <input type="hidden" name="field" value={row.field} />
            <fieldset class="space-y-1.5">
              <legend class="mb-1 text-sm">Set every file's {row.label} to:</legend>
              <label
                :for={value <- choices(row)}
                class="flex cursor-pointer items-center gap-2 text-sm"
              >
                <input
                  type="radio"
                  name="choice"
                  value={value}
                  checked={@choice == value}
                  class="radio radio-sm"
                />
                <span class="font-mono">{value}</span>
              </label>
              <label class="flex items-center gap-2 text-sm">
                <input
                  type="radio"
                  name="choice"
                  value="__other"
                  checked={@choice == "__other" or (choices(row) == [] and @choice == nil)}
                  class="radio radio-sm"
                />
                <input
                  type="text"
                  name="other"
                  value={@other}
                  placeholder="Another value"
                  phx-debounce="300"
                  class="input input-sm w-full max-w-md"
                />
              </label>
            </fieldset>

            <div
              :if={@plan}
              id={"#{@id}-#{row.field}-preview"}
              class="space-y-1 rounded-box bg-base-200/60 p-3 text-sm"
            >
              <p class="font-medium">
                {ngettext("1 file will change", "%{count} files will change", length(@plan.files))}
                <span :if={@plan.unwritable != []} class="font-normal text-warning">
                  · {ngettext(
                    "1 can't be written now",
                    "%{count} can't be written now",
                    length(@plan.unwritable)
                  )}
                </span>
              </p>
              <p :for={notice <- @plan.notices} class="text-info">{notice}</p>
              <details>
                <summary class="cursor-pointer text-subtle">Show the files</summary>
                <ul class="mt-1 max-h-64 space-y-0.5 overflow-y-auto">
                  <li
                    :for={entry <- @plan.files ++ @plan.unwritable}
                    class="font-mono text-xs"
                    data-file={entry.file.id}
                  >
                    {entry.file.relative_path}:
                    <span class="text-muted">
                      {preview_old(entry, @plan.field)}
                    </span>
                    → {Fields.shown(@plan.field, @plan.value)}
                    <span :if={entry[:reason]} class="font-sans text-warning">· {entry.reason}</span>
                  </li>
                </ul>
              </details>
            </div>

            <p :if={@error} class="text-sm text-error">{@error}</p>

            <div class="flex gap-2">
              <button
                type="submit"
                id={"#{@id}-#{row.field}-write"}
                disabled={is_nil(@plan) or @plan.files == []}
                class="btn btn-sm btn-primary"
              >
                {if @plan,
                  do: ngettext("Write 1 file", "Write %{count} files", length(@plan.files)),
                  else: "Write"}
              </button>
              <button
                type="button"
                phx-click="cancel"
                phx-target={@myself}
                class="btn btn-sm btn-ghost"
              >
                Cancel
              </button>
            </div>
          </.form>
        </li>
      </ul>

      <p
        :if={is_list(@rows) and @rows != [] and not Enum.any?(@rows, & &1.needs_fix?)}
        id={"#{@id}-all-ok"}
        class="text-sm text-muted"
      >
        <.icon name="hero-check-circle" class="size-4 text-success" />
        Every file agrees on these fields.
      </p>
    </section>
    """
  end

  defp preview_old(entry, field) do
    case entry.fields[field] do
      {old, _new} -> Fields.shown(field, old) || "empty"
      _ -> "empty"
    end
  end

  # The sources' values first, then the files' own.
  defp choices(row) do
    (Enum.map(row.sources, & &1.value) ++ Enum.map(row.values, & &1.value))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end
end
