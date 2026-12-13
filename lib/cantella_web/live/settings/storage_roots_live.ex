defmodule CantellaWeb.Settings.StorageRootsLive do
  use CantellaWeb, :live_view

  alias Cantella.Library
  alias Cantella.Library.StorageRoot

  on_mount {CantellaWeb.UserAuth, {:require, :manage_storage_roots}}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    {:ok, roots} = Library.list_storage_roots(scope)
    {:ok, removed} = Library.list_removed_storage_roots(scope)
    {:ok, scans} = Library.latest_scans(scope)

    if connected?(socket) do
      Library.subscribe_scans()
      Library.subscribe_storage_roots()
    end

    {:ok,
     socket
     |> assign(:page_title, "Storage Roots")
     |> assign(:form, to_form(Library.change_storage_root()))
     |> assign(:renaming_id, nil)
     |> assign(:checks, %{})
     |> assign(:checking, MapSet.new())
     |> assign(:browser, nil)
     |> assign(:scans, scans)
     |> assign(:problems, %{})
     |> assign(:removed, removed)
     |> assign(:move_plan, nil)
     |> assign(selecting: MapSet.new(), selected: MapSet.new(), bulk_plan: nil)
     |> load_misplaced()
     |> stream(:roots, roots)
     |> check_roots(roots)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        Storage Roots
        <:subtitle>
          The folders Cantella manages, as seen from inside the container.
        </:subtitle>
      </.header>

      <.root_list
        streams={@streams}
        renaming_id={@renaming_id}
        scans={@scans}
        problems={@problems}
        checks={@checks}
      />

      <.misplaced_files
        misplaced={@misplaced}
        selecting={@selecting}
        selected={@selected}
        bulk_plan={@bulk_plan}
        move_plan={@move_plan}
      />

      <.add_root form={@form} browser={@browser} />

      <.removed_roots removed={@removed} />
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :root_id, :string, required: true
  attr :scan, :map, default: nil
  attr :problems, :list, default: nil

  defp scan_summary(assigns) do
    ~H"""
    <div id={@id} data-status={@scan && @scan.status} class="mt-1 text-xs text-subtle">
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
        <li :if={@browser.loading?} class="px-3 py-1.5 text-muted">Loading…</li>
        <li :if={@browser.error} id="folder-error" class="px-3 py-1.5 text-error">
          {@browser.error}
        </li>
        <li
          :if={!@browser.loading? && !@browser.error && @browser.dirs == []}
          class="px-3 py-1.5 text-muted"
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
            <.icon name="hero-folder" class="size-4 text-muted" /> {dir}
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
    <span id={@id} class="text-xs text-muted">Checking…</span>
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
        reattached? = Enum.any?(socket.assigns.removed, &(&1.root.id == root.id))

        message =
          if reattached? do
            Library.start_scan(socket.assigns.current_scope, root)
            "Re-attached #{root.name}, with its files' history. Scanning it to find them."
          else
            "Added #{root.name}."
          end

        {:noreply,
         socket
         |> put_flash(:info, message)
         |> assign(:form, to_form(Library.change_storage_root()))
         |> reload_roots()}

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
    with_root(socket, id, fn root -> scan(socket, root) end)
  end

  def handle_event("set_rescan", %{"root_id" => id, "root" => params}, socket) do
    with_root(socket, id, fn root ->
      case Library.change_rescan_interval(socket.assigns.current_scope, root, params) do
        {:ok, root} ->
          {:noreply, stream_insert(socket, :roots, root)}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, "Couldn't change the rescan interval.")}
      end
    end)
  end

  def handle_event("set_holds", %{"root_id" => id, "root" => params}, socket) do
    with_root(socket, id, fn root ->
      case Library.change_holds(socket.assigns.current_scope, root, params) do
        {:ok, root} -> {:noreply, socket |> load_misplaced() |> stream_insert(:roots, root)}
        {:error, _} -> {:noreply, put_flash(socket, :error, "Couldn't change what it holds.")}
      end
    end)
  end

  def handle_event("plan_move", %{"release_id" => release_id, "from" => from, "to" => to}, socket) do
    scope = socket.assigns.current_scope

    with %StorageRoot{} = from <- Library.get_storage_root(from),
         %StorageRoot{} = to <- Library.get_storage_root(to),
         {:ok, plan} <- Library.plan_root_move(scope, release_id, from, to) do
      {:noreply, assign(socket, :move_plan, plan)}
    else
      _ -> {:noreply, put_flash(socket, :error, "Couldn't plan that move.")}
    end
  end

  def handle_event("select_mode", %{"root" => id}, socket) do
    selecting =
      if id in socket.assigns.selecting,
        do: MapSet.delete(socket.assigns.selecting, id),
        else: MapSet.put(socket.assigns.selecting, id)

    {:noreply, assign(socket, selecting: selecting, selected: MapSet.new(), bulk_plan: nil)}
  end

  def handle_event("tick", %{"id" => id}, socket) do
    selected =
      if id in socket.assigns.selected,
        do: MapSet.delete(socket.assigns.selected, id),
        else: MapSet.put(socket.assigns.selected, id)

    {:noreply, assign(socket, selected: selected, bulk_plan: nil)}
  end

  def handle_event("tick_all", %{"root" => id}, socket) do
    ids =
      for found <- socket.assigns.misplaced, found.root.id == id, r <- found.releases, do: r.id

    all? = ids != [] and Enum.all?(ids, &(&1 in socket.assigns.selected))

    selected =
      if all?,
        do: MapSet.difference(socket.assigns.selected, MapSet.new(ids)),
        else: MapSet.union(socket.assigns.selected, MapSet.new(ids))

    {:noreply, assign(socket, selected: selected, bulk_plan: nil)}
  end

  def handle_event("bulk_plan", %{"from" => from, "to" => to}, socket) do
    with %StorageRoot{} = from <- Library.get_storage_root(from),
         %StorageRoot{} = to <- Library.get_storage_root(to),
         found when not is_nil(found) <-
           Enum.find(socket.assigns.misplaced, &(&1.root.id == from.id)),
         {count, files, size} when count > 0 <- selection_stats(found, socket.assigns.selected) do
      {:noreply,
       assign(socket, :bulk_plan, %{from: from, to: to, count: count, files: files, size: size})}
    else
      _ -> {:noreply, put_flash(socket, :error, "Tick the Releases to move first.")}
    end
  end

  def handle_event("bulk_cancel", _params, socket),
    do: {:noreply, assign(socket, :bulk_plan, nil)}

  def handle_event("bulk_confirm", %{"from" => from, "to" => to}, socket) do
    scope = socket.assigns.current_scope

    with %StorageRoot{} = from <- Library.get_storage_root(from),
         %StorageRoot{} = to <- Library.get_storage_root(to),
         found when not is_nil(found) <-
           Enum.find(socket.assigns.misplaced, &(&1.root.id == from.id)) do
      ids = for r <- found.releases, r.id in socket.assigns.selected, do: r.id

      # Planning looks at every file, so it runs off the LiveView process.
      {:noreply,
       socket
       |> assign(:bulk_plan, nil)
       |> put_flash(:info, "Queuing the moves to #{to.name}…")
       |> start_async(:bulk_move, fn ->
         results = Enum.map(ids, &Library.queue_root_move(scope, &1, from, to))
         {to.name, Enum.count(results, &match?({:ok, _}, &1)), length(ids)}
       end)}
    else
      _ -> {:noreply, put_flash(socket, :error, "Couldn't start those moves.")}
    end
  end

  def handle_event("cancel_move", _params, socket),
    do: {:noreply, assign(socket, :move_plan, nil)}

  def handle_event(
        "confirm_move",
        %{"release_id" => release_id, "from" => from, "to" => to},
        socket
      ) do
    scope = socket.assigns.current_scope

    with %StorageRoot{} = from <- Library.get_storage_root(from),
         %StorageRoot{} = to <- Library.get_storage_root(to),
         {:ok, _job} <- Library.queue_root_move(scope, release_id, from, to) do
      {:noreply,
       socket
       |> assign(:move_plan, nil)
       |> put_flash(:info, "Moving to #{to.name}. Progress is in Activity.")}
    else
      _ -> {:noreply, put_flash(socket, :error, "Couldn't start that move.")}
    end
  end

  def handle_event("toggle_problems", %{"id" => id}, socket) do
    with_root(socket, id, fn root ->
      problems =
        if socket.assigns.problems[id] do
          Map.delete(socket.assigns.problems, id)
        else
          {:ok, list} =
            Library.list_scan_problems(socket.assigns.current_scope, socket.assigns.scans[id])

          Map.put(socket.assigns.problems, id, list)
        end

      {:noreply, socket |> assign(:problems, problems) |> stream_insert(:roots, root)}
    end)
  end

  def handle_event("recheck", %{"id" => id}, socket) do
    with_root(socket, id, fn root ->
      {:noreply,
       socket
       |> update(:checks, &Map.delete(&1, root.id))
       |> stream_insert(:roots, root)
       |> check_roots([root])}
    end)
  end

  def handle_event("start_rename", %{"id" => id}, socket) do
    with_root(socket, id, fn root ->
      {:noreply, socket |> assign(:renaming_id, id) |> stream_insert(:roots, root)}
    end)
  end

  def handle_event("cancel_rename", _params, socket) do
    id = socket.assigns.renaming_id
    socket = assign(socket, :renaming_id, nil)

    case id && Library.get_storage_root(id) do
      %StorageRoot{detached_at: nil} = root -> {:noreply, stream_insert(socket, :roots, root)}
      _ -> {:noreply, reload_roots(socket)}
    end
  end

  def handle_event("rename", %{"root_id" => id, "root" => params}, socket) do
    with_root(socket, id, fn root ->
      case Library.rename_storage_root(socket.assigns.current_scope, root, params) do
        {:ok, root} ->
          {:noreply, socket |> assign(:renaming_id, nil) |> stream_insert(:roots, root)}

        {:error, %Ecto.Changeset{} = changeset} ->
          [{_field, {message, _}} | _] = changeset.errors
          {:noreply, put_flash(socket, :error, "Name #{message}.")}

        {:error, :unauthorized} ->
          {:noreply, put_flash(socket, :error, "You don't have permission to do that.")}
      end
    end)
  end

  # Removing twice, or a root another session removed, is fine.
  def handle_event("remove", %{"id" => id}, socket) do
    socket = socket |> cancel_async({:check, id}) |> update(:checking, &MapSet.delete(&1, id))

    case Library.get_storage_root(id) do
      nil ->
        {:noreply, reload_roots(socket)}

      root ->
        case Library.remove_storage_root(socket.assigns.current_scope, root) do
          {:ok, _} ->
            {:noreply,
             socket
             |> put_flash(:info, "Stopped managing #{root.name}. Its files' history is kept.")
             |> reload_roots()}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Couldn't remove #{root.name}.")}
        end
    end
  end

  def handle_event("forget", %{"root_id" => id, "name" => typed}, socket) do
    case Library.get_storage_root(id) do
      nil ->
        {:noreply, reload_roots(socket)}

      root ->
        case Library.forget_storage_root(socket.assigns.current_scope, root, typed) do
          {:ok, _} ->
            {:noreply,
             socket |> put_flash(:info, "Forgot #{root.name} and its history.") |> reload_roots()}

          {:error, :name_mismatch} ->
            {:noreply, put_flash(socket, :error, "Type \"#{root.name}\" exactly to forget it.")}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Couldn't forget #{root.name}.")}
        end
    end
  end

  defp scan(socket, root) do
    case Library.start_scan(socket.assigns.current_scope, root) do
      {:ok, _scan} ->
        {:noreply, socket}

      {:error, :already_scanning} ->
        {:noreply, put_flash(socket, :error, "#{root.name} is already being scanned.")}

      {:error, :removed} ->
        {:noreply,
         socket |> put_flash(:error, "That Storage Root was removed.") |> reload_roots()}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "You don't have permission to do that.")}
    end
  end

  @impl true
  def handle_info(:storage_roots_changed, socket), do: {:noreply, reload_roots(socket)}

  def handle_info({:scan, scan}, socket) do
    case Library.get_storage_root(scan.storage_root_id) do
      nil ->
        {:noreply, socket}

      %StorageRoot{detached_at: %DateTime{}} ->
        {:noreply, socket}

      root ->
        socket =
          if scan.status in [:completed, :failed], do: load_misplaced(socket), else: socket

        {:noreply,
         socket
         |> update(:scans, &Map.put(&1, root.id, scan))
         |> update(:problems, &Map.delete(&1, root.id))
         |> stream_insert(:roots, root)}
    end
  end

  # Another session may have removed the root since this page loaded.
  defp with_root(socket, id, fun) do
    case Library.get_storage_root(id) do
      %StorageRoot{detached_at: nil} = root ->
        fun.(root)

      _ ->
        {:noreply,
         socket |> put_flash(:error, "That Storage Root was removed.") |> reload_roots()}
    end
  end

  # Shows every root as it is now, checking any this page hasn't seen.
  defp reload_roots(socket) do
    scope = socket.assigns.current_scope
    {:ok, roots} = Library.list_storage_roots(scope)
    {:ok, removed} = Library.list_removed_storage_roots(scope)
    ids = MapSet.new(roots, & &1.id)
    seen = MapSet.union(MapSet.new(Map.keys(socket.assigns.checks)), socket.assigns.checking)
    unchecked = Enum.reject(roots, &MapSet.member?(seen, &1.id))

    socket
    |> update(:checks, &Map.filter(&1, fn {id, _} -> MapSet.member?(ids, id) end))
    |> assign(:removed, removed)
    |> load_misplaced()
    |> stream(:roots, roots, reset: true)
    |> check_roots(unchecked)
  end

  defp load_misplaced(socket) do
    {:ok, misplaced} = Library.misplaced_files(socket.assigns.current_scope)
    assign(socket, :misplaced, misplaced)
  end

  defp selection_stats(found, selected) do
    chosen = Enum.filter(found.releases, &(&1.id in selected))

    {length(chosen), chosen |> Enum.map(& &1.files) |> Enum.sum(),
     chosen |> Enum.map(& &1.size) |> Enum.sum()}
  end

  defp other_kind("lossless"), do: "lossy"
  defp other_kind("lossy"), do: "lossless"

  # Filesystem checks can be slow on network mounts, so run them off the LiveView process.
  defp check_roots(socket, roots) do
    if connected?(socket) do
      Enum.reduce(roots, socket, fn root, socket ->
        socket
        |> update(:checking, &MapSet.put(&1, root.id))
        |> start_async({:check, root.id}, fn -> Library.check_storage_root(root) end)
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
  def handle_async(:bulk_move, {:ok, {name, queued, asked}}, socket) do
    message =
      if queued == asked,
        do:
          "Moving #{ngettext("1 Release", "%{count} Releases", queued)} to #{name}. Progress is in Activity.",
        else:
          "Moving #{queued} of #{asked} Releases to #{name}; the rest had nothing that could move."

    {:noreply,
     socket |> assign(selected: MapSet.new()) |> clear_flash() |> put_flash(:info, message)}
  end

  def handle_async(:bulk_move, {:exit, _reason}, socket),
    do: {:noreply, put_flash(socket, :error, "Couldn't queue those moves.")}

  def handle_async(:browse, _result, %{assigns: %{browser: nil}} = socket),
    do: {:noreply, socket}

  def handle_async(:browse, {:ok, {:ok, dirs}}, socket),
    do: {:noreply, update(socket, :browser, &%{&1 | dirs: dirs, loading?: false})}

  def handle_async(:browse, {:ok, {:error, reason}}, socket),
    do:
      {:noreply, update(socket, :browser, &%{&1 | loading?: false, error: browse_error(reason)})}

  def handle_async(:browse, {:exit, _reason}, socket),
    do: {:noreply, update(socket, :browser, &%{&1 | loading?: false, error: "Couldn't list it"})}

  def handle_async({:check, id}, {:ok, check}, socket),
    do: {:noreply, put_check(socket, id, check)}

  def handle_async({:check, id}, {:exit, _reason}, socket),
    do: {:noreply, put_check(socket, id, %{status: :unavailable, reason: "Check failed"})}

  # A check can finish after its root was renamed or removed, so show the
  # root as it is now, if it's still there.
  defp put_check(socket, id, check) do
    socket = update(socket, :checking, &MapSet.delete(&1, id))

    case Library.get_storage_root(id) do
      %StorageRoot{detached_at: nil} = root ->
        socket |> update(:checks, &Map.put(&1, id, check)) |> stream_insert(:roots, root)

      _ ->
        socket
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

  attr :streams, :any, required: true
  attr :renaming_id, :any, required: true
  attr :scans, :any, required: true
  attr :problems, :any, required: true
  attr :checks, :any, required: true

  defp root_list(assigns) do
    ~H"""
    <div
      id="roots"
      phx-update="stream"
      class="divide-y divide-base-300 rounded-lg border border-base-300"
    >
      <div id="roots-empty" class="hidden px-4 py-6 text-sm text-subtle only:block">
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
          <div class="truncate font-mono text-xs text-subtle">{root.path}</div>
          <.scan_summary
            id={"scan-#{root.id}"}
            root_id={root.id}
            scan={@scans[root.id]}
            problems={@problems[root.id]}
          />
          <form
            id={"rescan-#{root.id}"}
            phx-change="set_rescan"
            class="mt-1 flex items-center gap-2 text-xs text-subtle"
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
          <form
            id={"holds-#{root.id}"}
            phx-change="set_holds"
            class="mt-1 flex items-center gap-2 text-xs text-subtle"
          >
            <input type="hidden" name="root_id" value={root.id} />
            <label for={"holds-select-#{root.id}"}>Holds</label>
            <select
              id={"holds-select-#{root.id}"}
              name="root[holds]"
              class="select select-xs w-auto"
            >
              {Phoenix.HTML.Form.options_for_select(
                [
                  {"Any audio", "any"},
                  {"Lossless only (FLAC, ALAC)", "lossless"},
                  {"Lossy only (MP3, AAC, Opus…)", "lossy"}
                ],
                root.holds
              )}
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
            data-confirm={"Stop managing \"#{root.name}\"? Files on disk are not touched, and their history is kept: add the folder again to pick up where you left off."}
            class="btn btn-sm btn-ghost text-error"
          >
            Remove
          </.button>
        </div>
      </div>
    </div>
    """
  end

  attr :misplaced, :any, required: true
  attr :selecting, :any, required: true
  attr :selected, :any, required: true
  attr :bulk_plan, :any, required: true
  attr :move_plan, :any, required: true

  defp misplaced_files(assigns) do
    ~H"""
    <section
      :if={@misplaced != []}
      id="misplaced"
      class="space-y-4 rounded-lg border border-warning/50 p-4"
    >
      <div>
        <h2 class="flex items-center gap-2 font-semibold">
          <.icon name="hero-exclamation-triangle" class="size-5 text-warning" />
          Files in the wrong Storage Root
        </h2>
        <p class="text-sm text-subtle">
          These roots are set to hold one kind of audio, but have the other in them. Moving a
          Release copies its files to a root that holds their kind, checks each copy is identical,
          then puts the originals in the Recycle Bin. Their history is kept. Only audio files
          move: artwork and logs stay.
        </p>
      </div>

      <div :for={found <- @misplaced} id={"misplaced-#{found.root.id}"} class="space-y-2">
        <p class="text-sm font-medium">
          {found.root.name} holds {found.wanted} only, but has {ngettext(
            "1 %{kind} file",
            "%{count} %{kind} files",
            found.files,
            kind: other_kind(found.wanted)
          )}
          <span class="text-subtle">({CantellaWeb.Format.size(found.size)})</span>
        </p>

        <p
          :if={found.destinations == []}
          id={"no-destination-#{found.root.id}"}
          class="text-sm text-warning"
        >
          No other Storage Root holds {other_kind(found.wanted)} audio, so these can't be moved.
          Add one, or set an existing root to hold {other_kind(found.wanted)} (or any).
        </p>

        <div
          :if={found.not_in_a_release != []}
          id={"loose-#{found.root.id}"}
          class="space-y-1 text-xs"
        >
          <p class="text-subtle">
            {ngettext(
              "This file isn't in a Release, so can't be moved here. Open it to see why:",
              "These %{count} files aren't in a Release, so can't be moved here. Open one to see why:",
              length(found.not_in_a_release)
            )}
          </p>
          <ul class="space-y-1">
            <li :for={file <- found.not_in_a_release} class="flex flex-wrap items-baseline gap-x-2">
              <.link navigate={~p"/library/files/#{file.id}"} class="link break-all font-mono">
                {file.path}
              </.link>
              <span class="text-muted">{CantellaWeb.Format.size(file.size)}</span>
            </li>
          </ul>
        </div>

        <div :if={found.destinations != [] and found.releases != []} class="flex justify-end">
          <button
            id={"select-mode-#{found.root.id}"}
            type="button"
            phx-click="select_mode"
            phx-value-root={found.root.id}
            class="btn btn-xs"
          >
            {if found.root.id in @selecting, do: "Done selecting", else: "Select Releases to move"}
          </button>
        </div>

        <.bulk_move found={found} selecting={@selecting} selected={@selected} bulk_plan={@bulk_plan} />

        <.album_moves found={found} selecting={@selecting} move_plan={@move_plan} />
      </div>
    </section>
    """
  end

  attr :form, :any, required: true
  attr :browser, :any, required: true

  defp add_root(assigns) do
    ~H"""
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
    """
  end

  attr :removed, :any, required: true

  defp removed_roots(assigns) do
    ~H"""
    <section :if={@removed != []} id="removed-roots" class="rounded-lg border border-base-300 p-4">
      <h2 class="font-semibold">Removed Storage Roots</h2>
      <p class="mb-3 text-sm text-subtle">
        Cantella keeps the history and Tag Snapshots of their files. Add the same folder again to
        re-attach one, or forget it to delete that history for good.
      </p>
      <ul class="divide-y divide-base-300">
        <li
          :for={%{root: root, files: files} <- @removed}
          id={"removed-#{root.id}"}
          class="flex flex-wrap items-center gap-3 py-3"
        >
          <div class="min-w-0 flex-1">
            <div class="font-medium">{root.name}</div>
            <div class="truncate font-mono text-xs text-subtle">{root.path}</div>
            <div class="text-xs text-subtle">
              {ngettext("1 Audio File", "%{count} Audio Files", files)} with history · removed {Calendar.strftime(
                root.detached_at,
                "%-d %b %Y"
              )}
            </div>
          </div>
          <form id={"forget-#{root.id}"} phx-submit="forget" class="flex items-center gap-2">
            <input type="hidden" name="root_id" value={root.id} />
            <input
              type="text"
              name="name"
              placeholder={"Type \"#{root.name}\" to confirm"}
              aria-label={"Type #{root.name} to confirm forgetting it"}
              autocomplete="off"
              class="input input-sm w-56"
            />
            <button class="btn btn-sm btn-error btn-outline">Forget</button>
          </form>
        </li>
      </ul>
    </section>
    """
  end

  attr :found, :any, required: true
  attr :selecting, :any, required: true
  attr :selected, :any, required: true
  attr :bulk_plan, :any, required: true

  defp bulk_move(assigns) do
    ~H"""
    <div
      :if={@found.root.id in @selecting}
      id={"bulk-#{@found.root.id}"}
      class="rounded-lg border border-base-300"
    >
      <% {count, files, size} = selection_stats(@found, @selected) %>
      <label class="flex cursor-pointer items-center gap-3 border-b border-base-300 bg-base-200 px-3 py-2 text-sm">
        <input
          type="checkbox"
          id={"tick-all-#{@found.root.id}"}
          phx-click="tick_all"
          phx-value-root={@found.root.id}
          checked={count == length(@found.releases) and count > 0}
          class="checkbox checkbox-sm"
        />
        <span class="font-medium">Select all</span>
        <span id={"bulk-stats-#{@found.root.id}"} class="text-subtle">
          {count} of {length(@found.releases)} Releases selected · {ngettext(
            "1 file",
            "%{count} files",
            files
          )} · {CantellaWeb.Format.size(size)}
        </span>
      </label>
      <ul class="divide-y divide-base-300">
        <li :for={release <- @found.releases} id={"bulk-release-#{release.id}"}>
          <label class="flex cursor-pointer items-center gap-3 px-3 py-2 text-sm">
            <input
              type="checkbox"
              id={"tick-#{release.id}"}
              phx-click="tick"
              phx-value-id={release.id}
              checked={release.id in @selected}
              class="checkbox checkbox-sm"
            />
            <span class="min-w-0 flex-1">
              <span class="font-medium">{release.title}</span>
              <span :if={release.artist} class="text-subtle">· {release.artist}</span>
            </span>
            <span class="shrink-0 text-subtle">
              {ngettext("1 file", "%{count} files", release.files)} · {CantellaWeb.Format.size(
                release.size
              )}
            </span>
          </label>
        </li>
      </ul>
      <div class="space-y-2 border-t border-base-300 bg-base-200 px-3 py-2">
        <form
          :if={!@bulk_plan}
          id={"bulk-plan-#{@found.root.id}"}
          phx-submit="bulk_plan"
          class="flex flex-wrap items-center justify-end gap-2"
        >
          <input type="hidden" name="from" value={@found.root.id} />
          <select name="to" aria-label="Move to" class="select select-xs w-auto">
            {Phoenix.HTML.Form.options_for_select(
              Enum.map(@found.destinations, &{&1.name, &1.id}),
              nil
            )}
          </select>
          <button id={"bulk-preview-#{@found.root.id}"} class="btn btn-sm" disabled={count == 0}>
            Move {count} selected…
          </button>
        </form>
        <div
          :if={@bulk_plan && @bulk_plan.from.id == @found.root.id}
          id="bulk-confirm-panel"
          class="space-y-2 text-sm"
        >
          <p class="font-medium">
            Move {ngettext("1 Release", "%{count} Releases", @bulk_plan.count)} ({ngettext(
              "1 file",
              "%{count} files",
              @bulk_plan.files
            )}, {CantellaWeb.Format.size(@bulk_plan.size)}) from {@bulk_plan.from.name} to {@bulk_plan.to.name}?
          </p>
          <p class="text-xs text-subtle">
            Each file is copied, checked, then the original goes to the Recycle Bin. Anything
            that can't move stays where it is. Progress is in Activity.
          </p>
          <div class="flex gap-2">
            <form id="bulk-confirm" phx-submit="bulk_confirm">
              <input type="hidden" name="from" value={@bulk_plan.from.id} />
              <input type="hidden" name="to" value={@bulk_plan.to.id} />
              <button class="btn btn-sm btn-primary">Move them now</button>
            </form>
            <button
              id="bulk-cancel"
              type="button"
              phx-click="bulk_cancel"
              class="btn btn-sm btn-ghost"
            >
              Cancel
            </button>
          </div>
        </div>
      </div>
    </div>
    """
  end

  attr :found, :any, required: true
  attr :selecting, :any, required: true
  attr :move_plan, :any, required: true

  defp album_moves(assigns) do
    ~H"""
    <ul
      :if={@found.root.id not in @selecting}
      class="divide-y divide-base-300 rounded-lg border border-base-300"
    >
      <li
        :for={release <- @found.releases}
        id={"misplaced-release-#{release.id}"}
        class="space-y-2 px-3 py-2"
      >
        <form
          id={"plan-move-#{@found.root.id}-#{release.id}"}
          phx-submit="plan_move"
          class="flex flex-wrap items-center gap-2"
        >
          <input type="hidden" name="release_id" value={release.id} />
          <input type="hidden" name="from" value={@found.root.id} />
          <div class="min-w-0 flex-1 text-sm">
            <span class="font-medium">{release.title}</span>
            <span :if={release.artist} class="text-subtle">· {release.artist}</span>
            <span class="text-subtle">
              · {ngettext("1 file", "%{count} files", release.files)} · {CantellaWeb.Format.size(
                release.size
              )}
            </span>
          </div>
          <%= if @found.destinations != [] do %>
            <select name="to" aria-label="Move to" class="select select-xs w-auto">
              {Phoenix.HTML.Form.options_for_select(
                Enum.map(@found.destinations, &{&1.name, &1.id}),
                nil
              )}
            </select>
            <button class="btn btn-xs">Preview move</button>
          <% end %>
        </form>

        <div
          :if={
            @move_plan && @move_plan.release.id == release.id &&
              @move_plan.from.id == @found.root.id
          }
          id="move-preview"
          class="space-y-2 rounded-lg bg-base-200 p-3 text-xs"
        >
          <p class="font-medium">
            {ngettext("1 file", "%{count} files", length(@move_plan.files))} to {@move_plan.to.name}:
          </p>
          <ul class="space-y-0.5 font-mono">
            <li :for={entry <- @move_plan.files}>{entry.file.relative_path}</li>
          </ul>
          <ul :if={@move_plan.skipped != []} id="move-skipped" class="space-y-0.5 text-warning">
            <li :for={entry <- @move_plan.skipped}>
              <span class="font-mono">{entry.file.relative_path}</span> stays: {entry.reason}
            </li>
          </ul>
          <div class="flex gap-2">
            <form id="confirm-move" phx-submit="confirm_move">
              <input type="hidden" name="release_id" value={release.id} />
              <input type="hidden" name="from" value={@found.root.id} />
              <input type="hidden" name="to" value={@move_plan.to.id} />
              <button class="btn btn-xs btn-primary" disabled={@move_plan.files == []}>
                Move {ngettext("1 file", "%{count} files", length(@move_plan.files))}
              </button>
            </form>
            <button
              id="cancel-move"
              type="button"
              phx-click="cancel_move"
              class="btn btn-xs btn-ghost"
            >
              Cancel
            </button>
          </div>
        </div>
      </li>
    </ul>
    """
  end
end
