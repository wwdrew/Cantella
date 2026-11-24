defmodule CantellaWeb.Catalogue.ReleaseRenameLive do
  @moduledoc """
  Renaming a Release's files (ADR-0010): each Copy is previewed old → new
  with its Release's own Naming Pattern if it has one, else its Storage
  Root's, or a pattern being typed here, then renamed when the Editor says
  so. Under Advanced, the pattern typed can be saved on the Release, for
  names the library's pattern can't give it ("(Custom Remaster)").
  """
  use CantellaWeb, :live_view

  import CantellaWeb.RenamingComponents, only: [rename_preview: 1]

  alias Cantella.{Catalogue, Naming, Renaming}

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Catalogue.get_release(socket.assigns.current_scope, id) do
      {:ok, release} ->
        {:ok,
         socket
         |> assign(:page_title, "Rename files of #{release.title}")
         |> assign(:release, release)
         |> assign(:pattern, release.naming_pattern || "")
         |> assign(:library, Naming.library_pattern())
         |> preview()}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That Release isn't in the catalogue.")
         |> push_navigate(to: ~p"/releases")}
    end
  end

  @impl true
  def handle_event("change", %{"pattern" => pattern}, socket),
    do: {:noreply, socket |> assign(:pattern, pattern) |> preview()}

  def handle_event("save-pattern", _params, socket) do
    %{current_scope: scope, release: release, pattern: pattern} = socket.assigns

    case Naming.put_release_pattern(scope, release, pattern) do
      {:ok, release} ->
        {:noreply,
         socket
         |> assign(:release, release)
         |> assign(:pattern, release.naming_pattern || "")
         |> put_flash(:info, "Saved this Release's naming pattern.")
         |> preview()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "That pattern can't be saved. Fix it first.")}
    end
  end

  def handle_event("clear-pattern", _params, socket) do
    %{current_scope: scope, release: release} = socket.assigns
    {:ok, release} = Naming.put_release_pattern(scope, release, "")

    {:noreply,
     socket
     |> assign(:release, release)
     |> assign(:pattern, "")
     |> put_flash(:info, "This Release uses the usual naming pattern again.")
     |> preview()}
  end

  def handle_event("rename", _params, socket) do
    %{current_scope: scope, release: release, plan: plan} = socket.assigns
    {:ok, _rename} = Renaming.create(scope, release, plan)

    {:noreply,
     socket
     |> put_flash(:info, "Renaming #{release.title}'s files.")
     |> push_navigate(to: ~p"/releases/#{release.id}")}
  end

  # The plan is worked out afresh each time, so it reflects the disk now.
  # What's typed is previewed; blank previews the usual pattern, even when
  # the Release has a saved one.
  defp preview(socket) do
    %{current_scope: scope, release: release, pattern: pattern} = socket.assigns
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
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.link
        navigate={~p"/releases/#{@release.id}"}
        class="text-sm text-subtle hover:underline"
      >
        ← {@release.title}
      </.link>
      <.header>
        Rename files
        <:subtitle>
          Moves each file to where its Naming Pattern puts it, inside its own Storage Root.
          Nothing is overwritten, and you can undo it afterwards.
        </:subtitle>
      </.header>

      <.form for={%{}} id="rename-form" phx-change="change">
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
                navigate={~p"/organisation"}
                class="link"
              >Organisation</.link>.
            </p>
            <p :if={@error} id="rename-error" class="text-sm text-error">
              <.icon name="hero-exclamation-circle" class="size-4" /> {@error}
            </p>
            <div class="flex gap-2">
              <button
                type="button"
                id="save-pattern"
                phx-click="save-pattern"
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
        action={ngettext("Rename 1 file", "Rename %{count} files", length(@plan.files))}
      />
    </Layouts.app>
    """
  end
end
