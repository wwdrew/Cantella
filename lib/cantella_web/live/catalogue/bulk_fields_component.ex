defmodule CantellaWeb.Catalogue.BulkFieldsComponent do
  @moduledoc """
  The fields of an Artist, album or Release (`Tagging.BulkFields`), with
  every value their files hold, and a fix that sets one value on all of
  them at once: pick a value found, the sources' one, or type another;
  preview what changes; write it. The same at every level.
  """
  use CantellaWeb, :live_component

  import CantellaWeb.TaggingComponents, only: [tag_preview: 1]

  alias Cantella.Authorization
  alias Cantella.Tagging.BulkFields

  @impl true
  def mount(socket),
    do: {:ok, assign(socket, rows: :loading, fixing: nil, plan: nil, error: nil, notice: nil)}

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    first? = !socket.assigns[:loaded_for]

    socket =
      if first? or socket.assigns.loaded_for != socket.assigns.subject,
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
    {:noreply, assign(socket, fixing: field, plan: nil, error: nil, notice: nil)}
  end

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, fixing: nil, plan: nil, error: nil)}

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, plan: nil)}

  def handle_event("preview", %{"field" => field} = params, socket) do
    value =
      if params["choice"] in [nil, "", "__other"], do: params["other"], else: params["choice"]

    case BulkFields.plan(socket.assigns.scope, socket.assigns.subject, field_atom(field), value) do
      {:ok, plan} ->
        {:noreply, assign(socket, plan: plan, error: nil)}

      {:error, reason} ->
        {:noreply, assign(socket, error: error_text(reason))}
    end
  end

  def handle_event("write", _params, socket) do
    %{scope: scope, subject: subject, plan: plan} = socket.assigns

    case BulkFields.create(scope, subject, plan) do
      {:ok, _change} ->
        notice =
          ngettext("Writing 1 file.", "Writing %{count} files.", length(plan.files)) <>
            " Undo it from Tag History."

        {:noreply,
         socket
         |> assign(fixing: nil, plan: nil, error: nil, notice: notice)
         |> load()}

      {:error, _} ->
        {:noreply, assign(socket, error: "That couldn't be written.")}
    end
  end

  defp field_atom(field),
    do:
      Enum.find(
        BulkFields.fields(:release) ++ BulkFields.fields(:artist) ++ BulkFields.fields(:album),
        &(to_string(&1) == field)
      )

  defp error_text(:unchanged), do: "Every file already has that value."
  defp error_text(:empty), do: "Choose or type a value."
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
        <.link navigate={~p"/tags/history"} class="link">Tag History</.link>
      </p>

      <p :if={@rows == :loading} id={"#{@id}-loading"} class="text-sm text-muted">
        <.icon name="hero-arrow-path" class="size-4 motion-safe:animate-spin" /> Reading the tags…
      </p>
      <p :if={@rows == :failed} class="text-sm text-error">Couldn't read the tags.</p>

      <div :if={@plan} id={"#{@id}-preview"} class="panel space-y-3">
        <p class="font-medium">
          Set {Cantella.Tagging.Fields.label(@plan.field)} to
          <span class="font-mono">{Cantella.Tagging.Fields.shown(@plan.field, @plan.value)}</span>
        </p>
        <p :if={@error} class="text-sm text-error">{@error}</p>
        <.tag_preview plan={@plan} target={@myself} />
      </div>

      <ul :if={is_list(@rows) and !@plan} class="space-y-2">
        <li
          :for={row <- @rows}
          :if={row.needs_fix? or @show_ok}
          id={"#{@id}-#{row.field}"}
          data-needs-fix={to_string(row.needs_fix?)}
          class={["panel space-y-2", !row.needs_fix? && "opacity-70"]}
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
            phx-submit="preview"
            phx-target={@myself}
            class="space-y-2 pl-8"
          >
            <input type="hidden" name="field" value={row.field} />
            <p class="text-sm">Set every file's {row.label} to:</p>
            <label
              :for={value <- choices(row)}
              class="flex cursor-pointer items-center gap-2 text-sm"
            >
              <input type="radio" name="choice" value={value} class="radio radio-sm" />
              <span class="font-mono">{value}</span>
            </label>
            <label class="flex items-center gap-2 text-sm">
              <input
                type="radio"
                name="choice"
                value="__other"
                class="radio radio-sm"
                checked={choices(row) == []}
              />
              <input
                type="text"
                name="other"
                placeholder="Another value"
                class="input input-sm w-full max-w-md"
              />
            </label>
            <p :if={@error} class="text-sm text-error">{@error}</p>
            <div class="flex gap-2">
              <button type="submit" class="btn btn-sm btn-primary">Preview</button>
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

  # The sources' values first, then the files' own.
  defp choices(row) do
    (Enum.map(row.sources, & &1.value) ++ Enum.map(row.values, & &1.value))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end
end
