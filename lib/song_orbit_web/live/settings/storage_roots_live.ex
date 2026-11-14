defmodule SongOrbitWeb.Settings.StorageRootsLive do
  use SongOrbitWeb, :live_view

  alias SongOrbit.Library
  alias SongOrbit.Library.StorageRoot

  on_mount {SongOrbitWeb.UserAuth, {:require, :manage_storage_roots}}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    {:ok, roots} = Library.list_storage_roots(scope)
    {:ok, scans} = Library.latest_scans(scope)
    if connected?(socket), do: Library.subscribe_scans()

    {:ok,
     socket
     |> assign(:page_title, "Storage Roots")
     |> assign(:form, to_form(Library.change_storage_root()))
     |> assign(:renaming_id, nil)
     |> assign(:checks, %{})
     |> assign(:browser, nil)
     |> assign(:scans, scans)
     |> assign(:problems, %{})
     |> stream(:roots, roots)
     |> check_roots(roots)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Storage Roots
        <:subtitle>
          The folders SongOrbit manages, as seen from inside the container.
        </:subtitle>
      </.header>

      <div
        id="roots"
        phx-update="stream"
        class="divide-y divide-base-300 rounded-lg border border-base-300"
      >
        <div id="roots-empty" class="hidden px-4 py-6 text-sm text-base-content/70 only:block">
          No Storage Roots yet. Add the folder your music lives in below.
        </div>
        <div
          :for={{id, root} <- @streams.roots}
          id={id}
          class="flex flex-wrap items-center gap-3 px-4 py-3"
        >
          <div class="min-w-0 flex-1">
            <%= if @renaming_id == root.id do %>
              <.form
                for={to_form(%{"name" => root.name}, as: :root)}
                id={"rename-#{root.id}"}
                phx-submit="rename"
                class="flex items-center gap-2"
              >
                <input type="hidden" name="root_id" value={root.id} />
                <input
                  type="text"
                  name="root[name]"
                  value={root.name}
                  aria-label="New name"
                  class="input input-sm"
                  phx-mounted={JS.focus()}
                />
                <button class="btn btn-sm btn-primary">Save</button>
                <button type="button" phx-click="cancel_rename" class="btn btn-sm btn-ghost">
                  Cancel
                </button>
              </.form>
            <% else %>
              <div class="font-medium">{root.name}</div>
            <% end %>
            <div class="truncate font-mono text-xs text-base-content/70">{root.path}</div>
            <.scan_summary
              id={"scan-#{root.id}"}
              root_id={root.id}
              scan={@scans[root.id]}
              problems={@problems[root.id]}
            />
            <form
              id={"rescan-#{root.id}"}
              phx-change="set_rescan"
              class="mt-1 flex items-center gap-2 text-xs text-base-content/70"
            >
              <input type="hidden" name="root_id" value={root.id} />
              <label for={"rescan-interval-#{root.id}"}>Rescan</label>
              <select
                id={"rescan-interval-#{root.id}"}
                name="root[rescan_interval]"
                class="select select-xs w-auto"
              >
                {Phoenix.HTML.Form.options_for_select(rescan_options(), root.rescan_interval)}
              </select>
            </form>
          </div>
          <.status_badge id={"status-#{root.id}"} check={@checks[root.id]} />
          <div class="flex gap-1">
            <.button
              id={"scan-now-#{root.id}"}
              phx-click="scan"
              phx-value-id={root.id}
              disabled={scanning?(@scans[root.id])}
              class="btn btn-sm"
            >
              Scan now
            </.button>
            <.button
              id={"recheck-#{root.id}"}
              phx-click="recheck"
              phx-value-id={root.id}
              class="btn btn-sm btn-ghost"
            >
              Recheck
            </.button>
            <.button
              id={"start-rename-#{root.id}"}
              phx-click="start_rename"
              phx-value-id={root.id}
              class="btn btn-sm btn-ghost"
            >
              Rename
            </.button>
            <.button
              id={"remove-#{root.id}"}
              phx-click="remove"
              phx-value-id={root.id}
              data-confirm={"Stop managing \"#{root.name}\"? Files on disk are not touched."}
              class="btn btn-sm btn-ghost text-error"
            >
              Remove
            </.button>
          </div>
        </div>
      </div>

      <section class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-3 font-semibold">Add a Storage Root</h2>
        <.form
          for={@form}
          id="new-root-form"
          phx-change="validate"
          phx-submit="create"
          class="grid gap-x-3 sm:grid-cols-[14rem_1fr_auto_auto] sm:items-end"
        >
          <.input field={@form[:name]} label="Name" placeholder="Music" autocomplete="off" />
          <.input
            field={@form[:path]}
            label="Path"
            placeholder="/music"
            autocomplete="off"
            class="input w-full font-mono"
          />
          <.button type="button" id="browse-path" phx-click="browse" class="btn mb-2">
            <.icon name="hero-folder-open" class="size-4" /> Browse…
          </.button>
          <.button variant="primary" id="create-root" class="btn btn-primary mb-2">Add</.button>
        </.form>

        <.folder_browser :if={@browser} browser={@browser} />
      </section>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :root_id, :string, required: true
  attr :scan, :map, default: nil
  attr :problems, :list, default: nil

  defp scan_summary(assigns) do
    ~H"""
    <div id={@id} data-status={@scan && @scan.status} class="mt-1 text-xs text-base-content/70">
      <%= case @scan && @scan.status do %>
        <% nil -> %>
          Never scanned
        <% :queued -> %>
          Scan queued…
        <% :running -> %>
          <span class="loading loading-spinner loading-xs"></span> Scanning…
        <% :failed -> %>
          <span class="text-error">Scan failed: {@scan.error}</span>
        <% :completed -> %>
          {scan_counts(@scan)} · {Calendar.strftime(@scan.finished_at, "%-d %b %Y, %H:%M UTC")}
          <button
            :if={@scan.problems_found > 0}
            id={"toggle-problems-#{@root_id}"}
            type="button"
            phx-click="toggle_problems"
            phx-value-id={@root_id}
            class="link text-warning"
          >
            {ngettext("1 problem", "%{count} problems", @scan.problems_found)}
          </button>
      <% end %>
      <ul :if={@problems} id={"problems-#{@root_id}"} class="mt-1 space-y-0.5">
        <li :for={problem <- @problems} class="font-mono">
          {problem.path} <span class="font-sans text-warning">· {problem.reason}</span>
        </li>
        <li :if={length(@problems) < @scan.problems_found} class="italic">
          …and {@scan.problems_found - length(@problems)} more
        </li>
      </ul>
    </div>
    """
  end

  defp scan_counts(scan) do
    [
      ngettext("1 Audio File", "%{count} Audio Files", scan.files_seen),
      scan.files_added > 0 && "#{scan.files_added} new",
      scan.files_missing > 0 && "#{scan.files_missing} missing"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp scanning?(scan), do: scan != nil and scan.status in [:queued, :running]

  attr :browser, :map, required: true

  defp folder_browser(assigns) do
    ~H"""
    <div id="folder-browser" class="mt-2 rounded-lg border border-base-300">
      <div class="flex flex-wrap items-center gap-2 border-b border-base-300 px-3 py-2">
        <nav id="folder-crumbs" class="min-w-0 flex-1 truncate font-mono text-sm">
          <button
            :for={{label, path} <- crumbs(@browser.path)}
            type="button"
            phx-click="browse_to"
            phx-value-path={path}
            class="hover:underline"
          >
            {label}
          </button>
        </nav>
        <.button
          id="use-folder"
          type="button"
          phx-click="use_folder"
          disabled={@browser.error != nil}
          class="btn btn-sm btn-primary"
        >
          Use this folder
        </.button>
        <.button
          id="close-browser"
          type="button"
          phx-click="close_browser"
          class="btn btn-sm btn-ghost"
          aria-label="Close"
        >
          <.icon name="hero-x-mark" class="size-4" />
        </.button>
      </div>

      <ul class="max-h-72 overflow-y-auto py-1 text-sm">
        <li :if={@browser.parent}>
          <button
            id="folder-up"
            type="button"
            phx-click="browse_to"
            phx-value-path={@browser.parent}
            class="flex w-full items-center gap-2 px-3 py-1.5 text-left hover:bg-base-200"
          >
            <.icon name="hero-arrow-uturn-left" class="size-4" /> ..
          </button>
        </li>
        <li :if={@browser.loading?} class="px-3 py-1.5 text-base-content/60">Loading…</li>
        <li :if={@browser.error} id="folder-error" class="px-3 py-1.5 text-error">
          {@browser.error}
        </li>
        <li
          :if={!@browser.loading? && !@browser.error && @browser.dirs == []}
          class="px-3 py-1.5 text-base-content/60"
        >
          No folders in here.
        </li>
        <li :for={dir <- @browser.dirs}>
          <button
            type="button"
            phx-click="browse_to"
            phx-value-path={Path.join(@browser.path, dir)}
            class="flex w-full items-center gap-2 px-3 py-1.5 text-left hover:bg-base-200"
          >
            <.icon name="hero-folder" class="size-4 text-base-content/60" /> {dir}
          </button>
        </li>
      </ul>
    </div>
    """
  end

  # "/music/flac" -> [{"/", "/"}, {"music/", "/music"}, {"flac/", "/music/flac"}]
  defp crumbs(path) do
    ["/" | parts] = Path.split(path)

    parts
    |> Enum.scan("/", &Path.join(&2, &1))
    |> Enum.zip_with(parts, fn full, part -> {part <> "/", full} end)
    |> then(&[{"/", "/"} | &1])
  end

  attr :id, :string, required: true
  attr :check, :map, default: nil

  defp status_badge(%{check: nil} = assigns) do
    ~H"""
    <span id={@id} class="text-xs text-base-content/60">Checking…</span>
    """
  end

  defp status_badge(assigns) do
    ~H"""
    <span
      id={@id}
      data-status={@check.status}
      title={@check.reason}
      class={[
        "inline-flex items-center gap-1 rounded px-2 py-0.5 text-xs",
        @check.status == :ok && "bg-success/15 text-success",
        @check.status == :read_only && "bg-warning/15 text-warning",
        @check.status == :unavailable && "bg-error/15 text-error"
      ]}
    >
      <.icon name={status_icon(@check.status)} class="size-3.5" />
      {status_label(@check.status)}
      <span :if={@check.reason} class="hidden sm:inline">· {@check.reason}</span>
    </span>
    """
  end

  defp status_icon(:ok), do: "hero-check-circle"
  defp status_icon(:read_only), do: "hero-lock-closed"
  defp status_icon(:unavailable), do: "hero-exclamation-triangle"

  defp status_label(:ok), do: "Read & write"
  defp status_label(:read_only), do: "Read-only"
  defp status_label(:unavailable), do: "Unavailable"

  @impl true
  def handle_event("validate", %{"storage_root" => params}, socket) do
    {:noreply, assign(socket, :form, validated_form(params))}
  end

  def handle_event("create", %{"storage_root" => params}, socket) do
    case Library.create_storage_root(socket.assigns.current_scope, params) do
      {:ok, root} ->
        {:noreply,
         socket
         |> put_flash(:info, "Added #{root.name}.")
         |> assign(:form, to_form(Library.change_storage_root()))
         |> stream_insert(:roots, root)
         |> check_roots([root])}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "You don't have permission to do that.")}
    end
  end

  def handle_event("browse", _params, socket) do
    start =
      case socket.assigns.form.params["path"] do
        "/" <> _ = typed -> typed
        _ -> "/"
      end

    {:noreply, browse(socket, start)}
  end

  def handle_event("browse_to", %{"path" => path}, socket), do: {:noreply, browse(socket, path)}

  def handle_event("close_browser", _params, socket),
    do: {:noreply, assign(socket, :browser, nil)}

  def handle_event("use_folder", _params, socket) do
    path = socket.assigns.browser.path
    params = Map.put(socket.assigns.form.params, "path", path)

    params =
      if String.trim(params["name"] || "") == "",
        do: Map.put(params, "name", Path.basename(path)),
        else: params

    {:noreply, socket |> assign(:form, validated_form(params)) |> assign(:browser, nil)}
  end

  def handle_event("scan", %{"id" => id}, socket) do
    root = Library.get_storage_root!(id)

    case Library.start_scan(socket.assigns.current_scope, root) do
      {:ok, _scan} ->
        {:noreply, socket}

      {:error, :already_scanning} ->
        {:noreply, put_flash(socket, :error, "#{root.name} is already being scanned.")}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "You don't have permission to do that.")}
    end
  end

  def handle_event("set_rescan", %{"root_id" => id, "root" => params}, socket) do
    root = Library.get_storage_root!(id)

    case Library.change_rescan_interval(socket.assigns.current_scope, root, params) do
      {:ok, root} -> {:noreply, stream_insert(socket, :roots, root)}
      {:error, _} -> {:noreply, put_flash(socket, :error, "Couldn't change the rescan interval.")}
    end
  end

  def handle_event("toggle_problems", %{"id" => id}, socket) do
    problems =
      if socket.assigns.problems[id] do
        Map.delete(socket.assigns.problems, id)
      else
        {:ok, list} =
          Library.list_scan_problems(socket.assigns.current_scope, socket.assigns.scans[id])

        Map.put(socket.assigns.problems, id, list)
      end

    {:noreply,
     socket |> assign(:problems, problems) |> stream_insert(:roots, Library.get_storage_root!(id))}
  end

  def handle_event("recheck", %{"id" => id}, socket) do
    root = Library.get_storage_root!(id)

    {:noreply,
     socket
     |> update(:checks, &Map.delete(&1, root.id))
     |> stream_insert(:roots, root)
     |> check_roots([root])}
  end

  def handle_event("start_rename", %{"id" => id}, socket) do
    {:noreply,
     socket |> assign(:renaming_id, id) |> stream_insert(:roots, Library.get_storage_root!(id))}
  end

  def handle_event("cancel_rename", _params, socket) do
    root = Library.get_storage_root!(socket.assigns.renaming_id)
    {:noreply, socket |> assign(:renaming_id, nil) |> stream_insert(:roots, root)}
  end

  def handle_event("rename", %{"root_id" => id, "root" => params}, socket) do
    root = Library.get_storage_root!(id)

    case Library.rename_storage_root(socket.assigns.current_scope, root, params) do
      {:ok, root} ->
        {:noreply, socket |> assign(:renaming_id, nil) |> stream_insert(:roots, root)}

      {:error, %Ecto.Changeset{} = changeset} ->
        [{_field, {message, _}} | _] = changeset.errors
        {:noreply, put_flash(socket, :error, "Name #{message}.")}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "You don't have permission to do that.")}
    end
  end

  def handle_event("remove", %{"id" => id}, socket) do
    root = Library.get_storage_root!(id)

    case Library.delete_storage_root(socket.assigns.current_scope, root) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Stopped managing #{root.name}.")
         |> stream_delete(:roots, root)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Couldn't remove #{root.name}.")}
    end
  end

  @impl true
  def handle_info({:scan, scan}, socket) do
    case Library.get_storage_root(scan.storage_root_id) do
      nil ->
        {:noreply, socket}

      root ->
        {:noreply,
         socket
         |> update(:scans, &Map.put(&1, root.id, scan))
         |> update(:problems, &Map.delete(&1, root.id))
         |> stream_insert(:roots, root)}
    end
  end

  # Filesystem checks can be slow on network mounts, so run them off the LiveView process.
  defp check_roots(socket, roots) do
    if connected?(socket) do
      Enum.reduce(roots, socket, fn root, socket ->
        start_async(socket, {:check, root.id}, fn -> {root, Library.check_storage_root(root)} end)
      end)
    else
      socket
    end
  end

  defp validated_form(params) do
    %StorageRoot{}
    |> Library.change_storage_root(params)
    |> Map.put(:action, :validate)
    |> to_form()
  end

  defp browse(socket, path) do
    scope = socket.assigns.current_scope
    path = Path.expand(path)

    socket
    |> assign(:browser, %{path: path, parent: parent(path), dirs: [], loading?: true, error: nil})
    |> start_async(:browse, fn -> Library.list_directories(scope, path) end)
  end

  defp parent("/"), do: nil
  defp parent(path), do: Path.dirname(path)

  defp browse_error(:enoent), do: "Doesn't exist"
  defp browse_error(:enotdir), do: "Not a folder"
  defp browse_error(:eacces), do: "Not readable by the app"
  defp browse_error(:unauthorized), do: "You don't have permission to browse folders"
  defp browse_error(reason), do: "Can't be read (#{inspect(reason)})"

  @impl true
  def handle_async(:browse, _result, %{assigns: %{browser: nil}} = socket),
    do: {:noreply, socket}

  def handle_async(:browse, {:ok, {:ok, dirs}}, socket),
    do: {:noreply, update(socket, :browser, &%{&1 | dirs: dirs, loading?: false})}

  def handle_async(:browse, {:ok, {:error, reason}}, socket),
    do:
      {:noreply, update(socket, :browser, &%{&1 | loading?: false, error: browse_error(reason)})}

  def handle_async(:browse, {:exit, _reason}, socket),
    do: {:noreply, update(socket, :browser, &%{&1 | loading?: false, error: "Couldn't list it"})}

  def handle_async({:check, id}, {:ok, {_root, check}}, socket),
    do: {:noreply, put_check(socket, id, check)}

  def handle_async({:check, id}, {:exit, _reason}, socket),
    do: {:noreply, put_check(socket, id, %{status: :unavailable, reason: "Check failed"})}

  # A check can finish after its root was renamed or removed, so show the
  # root as it is now, if it's still there.
  defp put_check(socket, id, check) do
    case Library.get_storage_root(id) do
      nil -> socket
      root -> socket |> update(:checks, &Map.put(&1, id, check)) |> stream_insert(:roots, root)
    end
  end

  defp rescan_options do
    labels = %{
      nil => "Never",
      60 => "Every hour",
      360 => "Every 6 hours",
      1440 => "Daily",
      10_080 => "Weekly"
    }

    for minutes <- StorageRoot.rescan_intervals(), do: {labels[minutes], minutes || ""}
  end
end
