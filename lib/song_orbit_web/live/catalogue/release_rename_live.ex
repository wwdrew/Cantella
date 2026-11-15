defmodule SongOrbitWeb.Catalogue.ReleaseRenameLive do
  @moduledoc """
  Renaming a Release's files (ADR-0010): each Copy is previewed old → new
  with its Storage Root's Naming Pattern, or a pattern typed here for this
  once, then renamed when the Editor says so.
  """
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.RenamingComponents, only: [rename_preview: 1]

  alias SongOrbit.{Catalogue, Naming, Renaming}

  on_mount {SongOrbitWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Catalogue.get_release(socket.assigns.current_scope, id) do
      {:ok, release} ->
        {:ok,
         socket
         |> assign(:page_title, "Rename files of #{release.title}")
         |> assign(:release, release)
         |> assign(:pattern, "")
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

  def handle_event("rename", _params, socket) do
    %{current_scope: scope, release: release, plan: plan} = socket.assigns
    {:ok, _rename} = Renaming.create(scope, release, plan)

    {:noreply,
     socket
     |> put_flash(:info, "Renaming #{release.title}'s files.")
     |> push_navigate(to: ~p"/releases/#{release.id}")}
  end

  # The plan is worked out afresh each time, so it reflects the disk now.
  defp preview(socket) do
    %{current_scope: scope, release: release, pattern: pattern} = socket.assigns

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
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.link
        navigate={~p"/releases/#{@release.id}"}
        class="text-sm text-base-content/70 hover:underline"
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

      <.form for={%{}} id="rename-form" phx-change="change" class="space-y-2">
        <label for="rename-pattern" class="label">
          Pattern for this rename (optional, not saved)
        </label>
        <textarea
          name="pattern"
          id="rename-pattern"
          rows="3"
          spellcheck="false"
          phx-debounce="300"
          placeholder={@library}
          class="textarea w-full font-mono text-sm"
        >{@pattern}</textarea>
        <p class="text-xs text-base-content/60">
          Leave it blank to use the patterns set in <.link navigate={~p"/organisation"} class="link">Organisation</.link>.
        </p>
        <p :if={@error} id="rename-error" class="text-sm text-error">
          <.icon name="hero-exclamation-circle" class="size-4" /> {@error}
        </p>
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
