defmodule CantellaWeb.Catalogue.RenameComponent do
  @moduledoc """
  Renaming a Release's files in place on its page (ADR-0010, #169): each
  Copy is previewed old → new with its Release's own Naming Pattern if it
  has one, else its Storage Root's, or a pattern being typed here, then
  renamed when the Editor says so. Under Advanced, the pattern typed can
  be saved on the Release. Tells its page when it's done with
  `{:rename_closed, :renamed | :cancelled, message}`.
  """
  use CantellaWeb, :live_component

  import CantellaWeb.RenamingComponents, only: [rename_preview: 1]

  alias Cantella.{Catalogue, Naming, Renaming}

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    if socket.assigns[:loaded] == assigns.release_id do
      {:ok, socket}
    else
      case Catalogue.get_release(assigns.scope, assigns.release_id) do
        {:ok, release} ->
          {:ok,
           socket
           |> assign(
             loaded: release.id,
             release: release,
             pattern: release.naming_pattern || "",
             library: Naming.library_pattern()
           )
           |> preview()}

        {:error, _} ->
          send(self(), {:rename_closed, :cancelled, nil})
          {:ok, socket}
      end
    end
  end

  @impl true
  def handle_event("change", %{"pattern" => pattern}, socket),
    do: {:noreply, socket |> assign(:pattern, pattern) |> preview()}

  def handle_event("cancel", _params, socket) do
    send(self(), {:rename_closed, :cancelled, nil})
    {:noreply, socket}
  end

  def handle_event("save-pattern", _params, socket) do
    %{scope: scope, release: release, pattern: pattern} = socket.assigns

    case Naming.put_release_pattern(scope, release, pattern) do
      {:ok, release} ->
        send(self(), {:rename_flash, :info, "Saved this Release's naming pattern."})

        {:noreply,
         socket
         |> assign(:release, release)
         |> assign(:pattern, release.naming_pattern || "")
         |> preview()}

      {:error, _} ->
        send(self(), {:rename_flash, :error, "That pattern can't be saved. Fix it first."})
        {:noreply, socket}
    end
  end

  def handle_event("clear-pattern", _params, socket) do
    %{scope: scope, release: release} = socket.assigns
    {:ok, release} = Naming.put_release_pattern(scope, release, "")
    send(self(), {:rename_flash, :info, "This Release uses the usual naming pattern again."})

    {:noreply,
     socket
     |> assign(:release, release)
     |> assign(:pattern, "")
     |> preview()}
  end

  def handle_event("rename", _params, socket) do
    %{scope: scope, release: release, plan: plan} = socket.assigns
    {:ok, _rename} = Renaming.create(scope, release, plan)
    send(self(), {:rename_closed, :renamed, "Renaming #{release.title}'s files."})
    {:noreply, socket}
  end

  # The plan is worked out afresh each time, so it reflects the disk now.
  # What's typed is previewed; blank previews the usual pattern, even when
  # the Release has a saved one.
  defp preview(socket) do
    %{scope: scope, release: release, pattern: pattern} = socket.assigns
    release = if String.trim(pattern) == "", do: %{release | naming_pattern: nil}, else: release

    case Renaming.plan(scope, release, pattern: pattern) do
      {:ok, plan} ->
        socket |> assign(:plan, plan) |> assign(:error, nil)

      {:error, message} when is_binary(message) ->
        socket |> assign(:plan, nil) |> assign(:error, message)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id="rename-panel" class="panel animate-rise space-y-4">
      <div class="flex items-center justify-between gap-2">
        <h2 class="font-semibold">Rename files</h2>
        <button
          id="close-rename"
          type="button"
          phx-click="cancel"
          phx-target={@myself}
          class="btn btn-ghost btn-xs btn-square"
          aria-label="Close"
        >
          <.icon name="hero-x-mark" class="size-4" />
        </button>
      </div>
      <p class="text-sm text-muted">
        Moves each file to where its Naming Pattern puts it, inside its own Storage Root.
        Nothing is overwritten, and you can undo it afterwards.
      </p>

      <.form for={%{}} id="rename-form" phx-change="change" phx-target={@myself}>
        <details id="rename-advanced" class="group" open={@pattern != "" or @release.naming_pattern}>
          <summary class="cursor-pointer text-sm text-subtle hover:text-base-content">
            Advanced: this Release's naming pattern
            <span :if={@release.naming_pattern} class="badge badge-sm badge-soft badge-primary ml-1">
              saved
            </span>
          </summary>
          <div class="mt-2 space-y-2">
            <textarea
              name="pattern"
              id="rename-pattern"
              rows="3"
              spellcheck="false"
              phx-debounce="300"
              placeholder={@library}
              aria-label="Naming pattern for this Release"
              class="textarea w-full font-mono text-sm"
            >{@pattern}</textarea>
            <p class="text-xs text-muted">
              Picard's naming script, for example <code>%album% (Custom Remaster)</code>
              for the folder. Blank uses the patterns in <.link
                navigate={~p"/settings/metadata-rules"}
                class="link"
              >Metadata rules</.link>.
            </p>
            <p :if={@error} id="rename-error" class="text-sm text-error">
              <.icon name="hero-exclamation-circle" class="size-4" /> {@error}
            </p>
            <div class="flex gap-2">
              <button
                type="button"
                id="save-pattern"
                phx-click="save-pattern"
                phx-target={@myself}
                disabled={@error != nil or @pattern == (@release.naming_pattern || "")}
                class="btn btn-sm btn-primary"
              >
                Save for this Release
              </button>
              <button
                :if={@release.naming_pattern}
                type="button"
                id="clear-pattern"
                phx-click="clear-pattern"
                phx-target={@myself}
                class="btn btn-sm"
              >
                Use the usual pattern
              </button>
            </div>
          </div>
        </details>
      </.form>

      <.rename_preview
        :if={@plan}
        plan={@plan}
        target={@myself}
        action={ngettext("Rename 1 file", "Rename %{count} files", length(@plan.files))}
      />
    </section>
    """
  end
end
