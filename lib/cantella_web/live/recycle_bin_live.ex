defmodule CantellaWeb.RecycleBinLive do
  @moduledoc """
  The Recycle Bin (#132, #124): where removed files wait, never deleted
  but by Empty. An Admin sets its folder and how long before what's in
  it is listed in Needs attention.
  """
  use CantellaWeb, :live_view

  alias Cantella.Authorization
  alias Cantella.Library.RecycleBin
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(
       page_title: "Recycle Bin",
       can_edit: Authorization.can?(scope, :edit_library),
       can_set: Authorization.can?(scope, :manage_settings)
     )
     |> load()}
  end

  defp load(socket) do
    {:ok, batches} = RecycleBin.batches(socket.assigns.current_scope)

    assign(socket,
      path: RecycleBin.path(),
      default_path?: RecycleBin.default?(),
      days: RecycleBin.days(),
      stats: RecycleBin.stats(),
      batches: batches,
      now: DateTime.utc_now()
    )
  end

  @impl true
  def handle_event("settings", %{"path" => path, "days" => days}, socket) do
    scope = socket.assigns.current_scope

    with :ok <- RecycleBin.set_path(scope, path),
         {n, ""} <- Integer.parse(days),
         :ok <- RecycleBin.set_days(scope, n) do
      {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
    else
      {:error, message} when is_binary(message) -> {:noreply, put_flash(socket, :error, message)}
      _ -> {:noreply, put_flash(socket, :error, "Give a number of days from 1 to 3650.")}
    end
  end

  def handle_event("empty", %{"id" => id}, socket),
    do: on_batch(socket, id, &RecycleBin.empty/2, "Deleted for good.")

  def handle_event("restore", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    flash =
      with %{} = batch <- RecycleBin.get(id),
           {:ok, result} <- RecycleBin.restore(scope, batch) do
        restored(result)
      else
        nil -> {:error, "That batch is already gone."}
        {:error, :already_emptied} -> {:error, "That batch was already emptied."}
        {:error, :unauthorized} -> {:error, "You can't change the Recycle Bin."}
      end

    {:noreply, socket |> put_flash(elem(flash, 0), elem(flash, 1)) |> load()}
  end

  def handle_event("dismiss", %{"id" => id}, socket),
    do: on_batch(socket, id, &RecycleBin.dismiss/2, "Dismissed; the files stay.")

  defp restored(%{restored: n, failed: []}),
    do: {:info, ngettext("1 file put back.", "%{count} files put back.", n)}

  defp restored(%{restored: n, failed: [{path, why} | rest]}) do
    others = if rest == [], do: "", else: ", and #{length(rest)} more"
    {:error, "#{n} put back. #{Path.basename(path)} stayed: #{why}#{others}."}
  end

  # The batch may be gone, or emptied from another tab, by the time it's clicked.
  defp on_batch(socket, id, fun, done) do
    result =
      case RecycleBin.get(id) do
        nil -> {:error, :not_found}
        batch -> fun.(socket.assigns.current_scope, batch)
      end

    message =
      case result do
        {:ok, _} -> {:info, done}
        {:error, :not_found} -> {:error, "That batch is already gone."}
        {:error, :already_emptied} -> {:error, "That batch was already emptied."}
        {:error, :unauthorized} -> {:error, "You can't change the Recycle Bin."}
        {:error, message} when is_binary(message) -> {:error, message}
        {:error, _} -> {:error, "That couldn't be done."}
      end

    {:noreply, socket |> put_flash(elem(message, 0), elem(message, 1)) |> load()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Organisation" icon="hero-trash">
        Recycle Bin
        <:subtitle>
          Files Cantella removes go here, keeping their place in their Storage Root. Nothing here is
          deleted until you empty it, and Restore puts it back.
        </:subtitle>
      </.header>

      <p id="recycle-bin-stats" class="text-sm">
        <%= if @path do %>
          {Format.size(@stats.size) || "0 B"} in {ngettext(
            "1 batch",
            "%{count} batches",
            @stats.count
          )}
          <span :if={@stats.oldest}>· the oldest went in {Format.datetime(@stats.oldest)}</span>
          <span :if={@default_path?} id="recycle-bin-default" class="text-muted">
            · in Cantella's own data folder; put it somewhere else below if you'd rather
          </span>
        <% else %>
          No Recycle Bin is set, so nothing can be removed.
        <% end %>
      </p>

      <.form
        :if={@can_set}
        for={%{}}
        id="recycle-bin-settings"
        phx-submit="settings"
        class="mt-4 flex flex-wrap items-end gap-2 text-sm"
      >
        <label class="flex flex-col gap-1">
          Folder, outside every Storage Root
          <input
            type="text"
            name="path"
            value={@path}
            placeholder="/data/recycle-bin"
            class="input input-sm w-80"
          />
        </label>
        <label class="flex flex-col gap-1">
          List in Needs attention after
          <span class="flex items-center gap-1">
            <input
              type="number"
              name="days"
              value={@days}
              min="1"
              max="3650"
              class="input input-sm w-20"
            /> days
          </span>
        </label>
        <button class="btn btn-sm">Save</button>
      </.form>

      <ul
        :if={@batches != []}
        id="recycle-batches"
        class="mt-6 row-list"
      >
        <li :for={batch <- @batches} id={"batch-#{batch.id}"} class="space-y-1 px-4 py-3">
          <div class="flex flex-wrap items-center gap-2">
            <span class="font-medium">{batch.title}</span>
            <span class="text-xs text-muted">
              {ngettext("1 file", "%{count} files", length(batch.entries))} · {Format.size(batch.size)} · {Format.datetime(
                batch.inserted_at
              )}
            </span>
            <div :if={@can_edit} class="ml-auto flex gap-1">
              <button
                id={"restore-#{batch.id}"}
                phx-click="restore"
                phx-value-id={batch.id}
                class="btn btn-xs"
              >
                Restore
              </button>
              <button
                phx-click="empty"
                phx-value-id={batch.id}
                data-confirm={"Delete #{batch.title} for good? This can't be undone."}
                class="btn btn-xs btn-ghost text-error"
              >
                Empty
              </button>
              <button
                :if={!batch.dismissed_at}
                phx-click="dismiss"
                phx-value-id={batch.id}
                class="btn btn-xs btn-ghost"
              >
                Dismiss
              </button>
            </div>
          </div>
          <p :for={entry <- batch.entries} class="font-mono text-xs text-muted">
            {entry["to"]}
          </p>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
