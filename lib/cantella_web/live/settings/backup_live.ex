defmodule CantellaWeb.Settings.BackupLive do
  @moduledoc "Database backups (#212): where they go, how many are kept, and how the last went."
  use CantellaWeb, :live_view

  alias Cantella.Backup
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :manage_settings}}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Backups") |> load()}
  end

  defp load(socket), do: assign(socket, :status, Backup.status())

  @impl true
  def handle_event("save", %{"folder" => folder, "keep" => keep}, socket) do
    keep =
      case Integer.parse(keep) do
        {n, ""} -> n
        _ -> :invalid
      end

    case Backup.configure(socket.assigns.current_scope, folder, keep) do
      :ok -> {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
      {:error, :keep} -> {:noreply, put_flash(socket, :error, "Keep from 1 to 365.")}
      {:error, why} when is_binary(why) -> {:noreply, put_flash(socket, :error, why)}
      _ -> {:noreply, put_flash(socket, :error, "That couldn't be saved.")}
    end
  end

  def handle_event("now", _params, socket) do
    :ok = Backup.queue_now(socket.assigns.current_scope)

    {:noreply,
     put_flash(
       socket,
       :info,
       "Backing up. Activity & Jobs shows when it's done; reload to see it."
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        Backups
        <:subtitle>
          The database holds everything you've decided: links, choices, locks and history. A copy
          is made every day. Your music files aren't part of it.
        </:subtitle>
      </.header>

      <p id="backup-status" class="text-sm">
        <span :if={@status.last_success}>
          Last backed up {Format.datetime(@status.last_success)}.
        </span>
        <span :if={!@status.last_success}>Nothing has been backed up yet.</span>
        <span :if={@status.last_error} class="font-medium text-error">
          The last try failed: {@status.last_error}
        </span>
      </p>

      <p :if={@status.default?} id="backup-same-disk" class="mt-2 text-sm text-warning">
        These are kept beside Cantella's own data. Choose a folder on another disk, so a dead disk
        doesn't take both.
      </p>

      <.form for={%{}} id="backup-form" phx-submit="save" class="mt-6 space-y-3 text-sm">
        <label class="block">
          Folder
          <input
            type="text"
            name="folder"
            value={if !@status.default?, do: @status.folder}
            placeholder={@status.folder}
            class="input input-sm w-full max-w-lg"
          />
        </label>
        <label class="flex items-center gap-2">
          Keep the newest
          <input
            type="number"
            name="keep"
            value={@status.keep}
            min="1"
            max="365"
            class="input input-sm w-20"
          />
        </label>
        <button class="btn btn-sm">Save</button>
      </.form>

      <button id="backup-now" phx-click="now" class="btn btn-sm btn-primary mt-4">Back up now</button>

      <section id="export" class="mt-8 space-y-2 text-sm">
        <h2 class="text-lg font-semibold">Take your data elsewhere</h2>
        <p class="text-muted">
          A zip of everything Cantella knows that isn't in your files, as JSON and as
          spreadsheets. No passwords or API keys. It can't be loaded back in: for that, use a
          backup.
        </p>
        <.link href={~p"/settings/export"} id="export-download" class="btn btn-sm" download>
          Download export
        </.link>
      </section>

      <section class="mt-8 space-y-2 text-sm">
        <h2 class="text-lg font-semibold">What's there</h2>
        <p :if={@status.files == []} class="text-muted">No backups in {@status.folder}.</p>
        <ul class="font-mono">
          <li :for={name <- @status.files}>{name}</li>
        </ul>
        <p class="text-muted">
          To restore one, stop Cantella and run
          <code>pg_restore --clean --if-exists -d cantella &lt;file&gt;</code>
          against your database.
        </p>
      </section>
    </Layouts.app>
    """
  end
end
