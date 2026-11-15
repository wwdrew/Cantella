defmodule SongOrbitWeb.Renaming.RenameLive do
  @moduledoc """
  One Rename: what moved where and what stayed, live while it runs. Editors
  can undo it (`?undo=1` opens the preview), or finish one SongOrbit was
  interrupted in.
  """
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.RenamingComponents

  alias SongOrbit.{Authorization, Renaming}
  alias SongOrbitWeb.Format

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    rename = Renaming.get!(id)
    if connected?(socket) && rename.release_id, do: Renaming.subscribe(rename.release_id)

    {:ok,
     socket
     |> assign(:page_title, rename.summary)
     |> assign(:can_edit, Authorization.can?(socket.assigns.current_scope, :edit_library))
     |> assign(:rename, rename)
     |> assign(:undo, nil)}
  end

  @impl true
  def handle_params(%{"undo" => "1"}, _uri, socket) do
    if socket.assigns.can_edit and undoable?(socket.assigns.rename) do
      {:ok, plan} = Renaming.undo_plan(socket.assigns.current_scope, socket.assigns.rename)
      {:noreply, assign(socket, :undo, plan)}
    else
      {:noreply, socket}
    end
  end

  def handle_params(_params, _uri, socket), do: {:noreply, assign(socket, :undo, nil)}

  @impl true
  def handle_event("undo", _params, socket),
    do: {:noreply, push_patch(socket, to: ~p"/renames/#{socket.assigns.rename.id}?undo=1")}

  def handle_event("rename", _params, socket) do
    %{current_scope: scope, rename: rename, undo: plan} = socket.assigns

    case Renaming.undo(scope, rename, plan) do
      {:ok, undo} ->
        {:noreply,
         socket
         |> put_flash(:info, "Putting the files back.")
         |> push_navigate(to: ~p"/renames/#{undo.id}")}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("finish", _params, socket) do
    {:ok, _} = Renaming.finish(socket.assigns.current_scope, socket.assigns.rename)
    {:noreply, assign(socket, :rename, Renaming.get!(socket.assigns.rename.id))}
  end

  @impl true
  def handle_info({:rename, _rename}, socket),
    do: {:noreply, assign(socket, :rename, Renaming.get!(socket.assigns.rename.id))}

  defp undoable?(rename),
    do:
      rename.status in [:completed, :interrupted] and
        Enum.any?(rename.files, &(&1.status == :renamed))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.link navigate={~p"/renames"} class="text-sm text-base-content/70 hover:underline">
        ← Rename history
      </.link>
      <.header>
        <.rename_kind rename={@rename} /> {@rename.summary}
        <:subtitle>
          {Format.datetime(@rename.inserted_at)} · {(@rename.user && @rename.user.username) ||
            "SongOrbit"}
          <span :if={@rename.release}>
            ·
            <.link navigate={~p"/releases/#{@rename.release.id}"} class="link">
              {@rename.release.title}
            </.link>
          </span>
          <span :if={@rename.undo_of}>
            · undoes
            <.link navigate={~p"/renames/#{@rename.undo_of.id}"} class="link">
              {@rename.undo_of.summary}
            </.link>
          </span>
        </:subtitle>
        <:actions :if={@can_edit and !@undo}>
          <button
            :if={@rename.status == :interrupted}
            id="finish-rename"
            phx-click="finish"
            class="btn btn-sm btn-primary"
          >
            Finish renaming
          </button>
          <button :if={undoable?(@rename)} id="undo-rename" phx-click="undo" class="btn btn-sm">
            Undo…
          </button>
        </:actions>
      </.header>

      <div
        :if={@rename.status == :interrupted}
        id="rename-interrupted"
        class="alert alert-warning text-sm"
      >
        <.icon name="hero-exclamation-triangle" class="size-5" />
        SongOrbit stopped part way through this rename. The files still waiting are where they
        were. Finish renaming them, or undo the ones that moved.
      </div>
      <p :for={undo <- @rename.undone_by} class="text-sm text-base-content/70">
        Undone by <.link navigate={~p"/renames/#{undo.id}"} class="link">{undo.summary}</.link>
      </p>

      <%= if @undo do %>
        <h2 class="text-lg font-semibold">Undo this rename</h2>
        <.rename_preview
          plan={@undo}
          undo
          action={ngettext("Put 1 file back", "Put %{count} files back", length(@undo.files))}
        />
      <% else %>
        <p class="text-sm" id="rename-status" data-status={@rename.status}>
          <span
            :if={@rename.status in [:pending, :running]}
            class="loading loading-spinner loading-xs"
          />
          {status_text(@rename)} · {rename_counts(@rename)}
        </p>
        <ul id="rename-files" class="divide-y divide-base-300 rounded-box border border-base-300">
          <li
            :for={file <- @rename.files}
            id={"rename-file-#{file.id}"}
            data-status={file.status}
            class="px-4 py-2 text-xs"
          >
            <p class="font-mono text-base-content/50">
              {file.from_path} <span class="font-sans">· {file.storage_root.name}</span>
            </p>
            <p :if={file.to_path} class="font-mono">→ {file.to_path}</p>
            <p class={["font-sans", file.status in [:skipped, :failed] && "text-warning"]}>
              {file_status(file)}
            </p>
          </li>
        </ul>
        <p
          :if={@rename.details["removed_folders"] not in [nil, []]}
          class="text-sm text-base-content/70"
        >
          Removed empty folders:
          <span class="font-mono text-xs">{Enum.join(@rename.details["removed_folders"], ", ")}</span>
        </p>
      <% end %>
    </Layouts.app>
    """
  end

  defp status_text(%{status: :pending}), do: "Waiting to start"
  defp status_text(%{status: :running}), do: "Renaming"
  defp status_text(%{status: :completed}), do: "Done"
  defp status_text(%{status: :interrupted}), do: "Interrupted"

  defp file_status(%{status: :renamed, audio_file_id: nil}), do: "Followed its folder's audio"
  defp file_status(%{status: :renamed}), do: "Renamed"
  defp file_status(%{status: :pending}), do: "Waiting"
  defp file_status(%{reason: reason}), do: reason
end
