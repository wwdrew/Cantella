defmodule CantellaWeb.Settings.AcquisitionLive do
  @moduledoc """
  Settings → Acquisition (#119): Prowlarr, whose indexers are searched,
  Torznab and Newznab indexers added directly (#125), and the Download
  Clients Cantella sends downloads to, each with its
  Remote Path Mappings and a health check, as Lidarr has them.
  """
  use CantellaWeb, :live_view

  alias Cantella.Acquisition
  alias Cantella.Acquisition.{DownloadClient, Import, Indexer}
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :manage_settings}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Acquisition.subscribe()

    {:ok,
     socket
     |> assign(
       page_title: "Acquisition",
       editing: nil,
       form: nil,
       indexer_editing: nil,
       indexer_form: nil,
       checking: MapSet.new()
     )
     |> load()}
  end

  @impl true
  def handle_info({:acquisition, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  defp load(socket) do
    prowlarr = Acquisition.prowlarr()

    assign(socket,
      prowlarr: prowlarr,
      prowlarr_status: Acquisition.prowlarr_status(),
      prowlarr_form: to_form(%{"url" => (prowlarr && prowlarr.url) || ""}, as: :prowlarr),
      indexers: Acquisition.indexers(),
      clients: Acquisition.list_clients(),
      import_roots: %{"lossless" => Import.root("lossless"), "lossy" => Import.root("lossy")},
      roots:
        Enum.filter(
          elem(Cantella.Library.list_storage_roots(socket.assigns.current_scope), 1),
          &Import.writable?/1
        ),
      remove_when_done: Import.remove_when_done?(),
      soulseek_automatic: Acquisition.soulseek_automatic?(),
      failures:
        Map.new(
          ~w(torrent_stall_hours soulseek_queue_hours soulseek_idle_hours soulseek_user_days),
          &{&1, Cantella.Acquisition.Failures.setting(&1)}
        ),
      now: DateTime.utc_now()
    )
  end

  @impl true
  def handle_event("prowlarr-save", %{"prowlarr" => %{"url" => url, "api_key" => key}}, socket) do
    case Acquisition.set_prowlarr(socket.assigns.current_scope, url, key) do
      :ok ->
        {:noreply, socket |> put_flash(:info, "Prowlarr is connected.") |> load()}

      {:error, message} when is_binary(message) ->
        {:noreply,
         socket
         |> put_flash(:error, message)
         |> assign(:prowlarr_form, to_form(%{"url" => url}, as: :prowlarr))}
    end
  end

  def handle_event("prowlarr-sync", _params, socket) do
    case Acquisition.sync_indexers() do
      :ok -> {:noreply, socket |> put_flash(:info, "Indexers read again.") |> load()}
      {:error, message} -> {:noreply, socket |> put_flash(:error, message) |> load()}
    end
  end

  def handle_event("indexer-new", %{"kind" => kind}, socket) when kind in ~w(torznab newznab) do
    {:noreply, edit_indexer(socket, %Indexer{kind: kind, name: Indexer.kind_name(kind)})}
  end

  def handle_event("indexer-edit", %{"id" => id}, socket),
    do: with_indexer(socket, id, &edit_indexer(socket, &1))

  def handle_event("indexer-cancel", _params, socket),
    do: {:noreply, assign(socket, indexer_editing: nil, indexer_form: nil)}

  def handle_event("indexer-save", %{"indexer" => params}, socket) do
    case Acquisition.save_indexer(
           socket.assigns.current_scope,
           socket.assigns.indexer_editing,
           params
         ) do
      {:ok, indexer} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{indexer.name} is added.")
         |> assign(indexer_editing: nil, indexer_form: nil)
         |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :indexer_form, to_form(changeset, as: :indexer))}
    end
  end

  def handle_event("indexer-delete", %{"id" => id}, socket) do
    with_indexer(socket, id, fn indexer ->
      :ok = Acquisition.delete_indexer(socket.assigns.current_scope, indexer)
      socket |> put_flash(:info, "Indexer removed.") |> load()
    end)
  end

  def handle_event("prowlarr-remove", _params, socket) do
    :ok = Acquisition.remove_prowlarr(socket.assigns.current_scope)
    {:noreply, socket |> put_flash(:info, "Prowlarr is disconnected.") |> load()}
  end

  def handle_event("import-root", %{"kind" => kind, "root" => root_id}, socket)
      when kind in ~w(lossless lossy) do
    case Import.set_root(socket.assigns.current_scope, kind, root_id) do
      :ok -> {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
      _ -> {:noreply, put_flash(socket, :error, "That Storage Root can't take it.")}
    end
  end

  def handle_event("soulseek-automatic", %{"on" => on}, socket) do
    :ok = Acquisition.set_soulseek_automatic(socket.assigns.current_scope, on == "true")
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("failures", params, socket) do
    results =
      for {key, value} <- Map.take(params, Map.keys(socket.assigns.failures)) do
        case Integer.parse(value) do
          {n, ""} -> Cantella.Acquisition.Failures.set(socket.assigns.current_scope, key, n)
          _ -> {:error, :invalid}
        end
      end

    if Enum.all?(results, &(&1 == :ok)),
      do: {:noreply, socket |> put_flash(:info, "Saved.") |> load()},
      else: {:noreply, put_flash(socket, :error, "Give whole numbers from 0 to 720.")}
  end

  def handle_event("import-remove", %{"on" => on}, socket) do
    :ok = Import.set_remove_when_done(socket.assigns.current_scope, on == "true")
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("client-new", %{"kind" => kind}, socket)
      when kind in ["qbittorrent", "transmission", "deluge", "sabnzbd", "nzbget", "slskd"] do
    client = %DownloadClient{
      kind: kind,
      name: DownloadClient.kind_name(kind),
      url:
        case kind do
          "qbittorrent" -> "http://localhost:8080"
          "transmission" -> "http://localhost:9091"
          "deluge" -> "http://localhost:8112"
          "sabnzbd" -> "http://localhost:8085"
          "nzbget" -> "http://localhost:6789"
          "slskd" -> "http://localhost:5030"
        end
    }

    {:noreply, edit(socket, client)}
  end

  def handle_event("client-edit", %{"id" => id}, socket),
    do: with_client(socket, id, &edit(socket, &1))

  def handle_event("client-cancel", _params, socket),
    do: {:noreply, assign(socket, editing: nil, form: nil)}

  def handle_event("client-validate", %{"download_client" => params}, socket) do
    changeset =
      socket.assigns.editing
      |> Acquisition.change_client(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("client-save", %{"download_client" => params}, socket) do
    case Acquisition.save_client(socket.assigns.current_scope, socket.assigns.editing, params) do
      {:ok, client} ->
        message =
          if client.problems == [],
            do: "#{client.name} is connected.",
            else: "#{client.name} is saved, but needs a look."

        {:noreply,
         socket |> put_flash(:info, message) |> assign(editing: nil, form: nil) |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("client-check", %{"id" => id}, socket) do
    with_client(socket, id, fn client ->
      socket
      |> update(:checking, &MapSet.put(&1, id))
      |> start_async({:check, id}, fn -> Acquisition.check_client(client) end)
    end)
  end

  def handle_event("client-delete", %{"id" => id}, socket) do
    with_client(socket, id, fn client ->
      :ok = Acquisition.delete_client(socket.assigns.current_scope, client)
      socket |> put_flash(:info, "Download Client removed.") |> load()
    end)
  end

  @impl true
  def handle_async({:check, id}, _result, socket),
    do: {:noreply, socket |> update(:checking, &MapSet.delete(&1, id)) |> load()}

  # Removed in another tab, or by another Admin, since the page loaded.
  defp with_indexer(socket, id, fun),
    do: found(socket, Acquisition.get_indexer(id), "That indexer is already gone.", fun)

  defp with_client(socket, id, fun),
    do: found(socket, Acquisition.get_client(id), "That Download Client is already gone.", fun)

  defp found(socket, nil, gone, _fun),
    do: {:noreply, socket |> put_flash(:error, gone) |> load()}

  defp found(_socket, record, _gone, fun), do: {:noreply, fun.(record)}

  defp edit_indexer(socket, indexer),
    do:
      assign(socket,
        indexer_editing: indexer,
        indexer_form: to_form(Acquisition.change_indexer(indexer), as: :indexer)
      )

  defp edit(socket, client),
    do: assign(socket, editing: client, form: to_form(Acquisition.change_client(client)))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        Acquisition
        <:subtitle>
          Where Cantella searches for music, and what downloads it. Prowlarr is only searched;
          Cantella talks to each Download Client itself, as Lidarr does.
        </:subtitle>
      </.header>

      <.prowlarr_section
        prowlarr={@prowlarr}
        prowlarr_status={@prowlarr_status}
        prowlarr_form={@prowlarr_form}
      />

      <.indexers_section
        indexer_editing={@indexer_editing}
        indexers={@indexers}
        now={@now}
        indexer_form={@indexer_form}
      />

      <.clients_section
        editing={@editing}
        clients={@clients}
        form={@form}
        checking={@checking}
        soulseek_automatic={@soulseek_automatic}
      />

      <.failures_panel failures={@failures} />

      <.import_panel import_roots={@import_roots} roots={@roots} remove_when_done={@remove_when_done} />
    </Layouts.app>
    """
  end

  attr :prowlarr, :map
  attr :status, :map

  defp prowlarr_status(assigns) do
    ~H"""
    <span :if={!@prowlarr} id="prowlarr-status" data-status="off" class="text-sm text-muted">
      Not connected
    </span>
    <span
      :if={@prowlarr && @status && @status.error}
      id="prowlarr-status"
      data-status="failing"
      class="text-sm text-warning"
    >
      <.icon name="hero-exclamation-triangle" class="size-4" /> {@status.error}
    </span>
    <span
      :if={@prowlarr && @status && !@status.error}
      id="prowlarr-status"
      data-status="connected"
      class="text-sm"
    >
      <.icon name="hero-check-circle" class="size-4 text-success" />
      Connected, version {@status.version} · checked {Format.datetime(@status.checked_at)}
    </span>
    """
  end

  attr :indexer, Indexer, required: true
  attr :now, DateTime, required: true

  defp indexer_health(assigns) do
    ~H"""
    <%= cond do %>
      <% !@indexer.enabled -> %>
        Off in Prowlarr
      <% !Indexer.music?(@indexer) -> %>
        Lists no music, so isn't searched
      <% Indexer.backed_off?(@indexer, @now) -> %>
        <span class="text-warning">
          {String.capitalize(@indexer.last_error || "failing")}; resting until {Format.datetime(
            @indexer.backoff_until
          )}
        </span>
      <% @indexer.failures > 0 -> %>
        <span class="text-warning">{String.capitalize(@indexer.last_error || "failing")}</span>
      <% true -> %>
        <.icon name="hero-check-circle" class="size-4 text-success" />
    <% end %>
    """
  end

  attr :form, :any, required: true
  attr :client, DownloadClient, required: true

  defp client_form(assigns) do
    ~H"""
    <.form
      for={@form}
      id="client-form"
      phx-change="client-validate"
      phx-submit="client-save"
      class="space-y-2 rounded-box bg-base-200 p-4"
    >
      <h3 class="font-medium">
        {if @client.id,
          do: "Edit #{@client.name}",
          else: "Add #{DownloadClient.kind_name(@client.kind)}"}
      </h3>
      <input type="hidden" name="download_client[kind]" value={@client.kind} />
      <div class="grid gap-x-4 sm:grid-cols-2">
        <.input field={@form[:name]} label="Name" />
        <.input field={@form[:url]} label="Address" placeholder="http://qbittorrent:8080" />
        <%= if @client.kind in ["qbittorrent", "transmission", "deluge", "nzbget"] do %>
          <.input
            :if={@client.kind != "deluge"}
            field={@form[:username]}
            label="Username"
            autocomplete="off"
          />
          <.input
            field={@form[:password]}
            type="password"
            value=""
            label="Password"
            placeholder={if @client.password, do: "Saved: leave blank to keep it"}
            autocomplete="new-password"
          />
        <% else %>
          <.input
            field={@form[:api_key]}
            type="password"
            value=""
            label="API key"
            placeholder={
              if @client.api_key, do: "Saved: leave blank to keep it", else: "From Config → General"
            }
            autocomplete="off"
          />
        <% end %>
        <.input
          field={@form[:category]}
          label={
            case @client.kind do
              "slskd" -> "Folder inside slskd's downloads"
              "transmission" -> "Folder inside Transmission's downloads"
              "deluge" -> "Label"
              _ -> "Category"
            end
          }
        />
        <.input
          field={@form[:priority]}
          type="number"
          min="1"
          max="50"
          label="Priority (1 is tried first)"
        />
      </div>
      <.input field={@form[:enabled]} type="checkbox" label="Send downloads to it" />

      <fieldset class="space-y-1">
        <legend class="text-sm font-medium">Remote Path Mappings</legend>
        <p class="text-xs text-muted">
          When {DownloadClient.kind_name(@client.kind)} runs in another container, the folders it
          reports may be somewhere else here. Map each one it reports to where Cantella sees it.
        </p>
        <.inputs_for :let={mapping} field={@form[:path_mappings]}>
          <div class="flex flex-wrap items-end gap-2">
            <input type="hidden" name="download_client[mappings_sort][]" value={mapping.index} />
            <.input
              field={mapping[:remote]}
              label="It reports"
              placeholder="/downloads"
              class="input input-sm"
            />
            <.input
              field={mapping[:local]}
              label="Cantella sees"
              placeholder="/mnt/downloads"
              class="input input-sm"
            />
            <button
              type="button"
              name="download_client[mappings_drop][]"
              value={mapping.index}
              phx-click={JS.dispatch("change")}
              class="btn btn-sm btn-ghost mb-2"
              aria-label="Remove this mapping"
            >
              <.icon name="hero-x-mark" class="size-4" />
            </button>
          </div>
        </.inputs_for>
        <input type="hidden" name="download_client[mappings_drop][]" />
        <button
          type="button"
          id="mapping-add"
          name="download_client[mappings_sort][]"
          value="new"
          phx-click={JS.dispatch("change")}
          class="btn btn-xs"
        >
          <.icon name="hero-plus" class="size-3" /> Add a mapping
        </button>
      </fieldset>

      <div class="flex gap-2">
        <button class="btn btn-sm btn-primary">Save and check</button>
        <button type="button" phx-click="client-cancel" class="btn btn-sm btn-ghost">Cancel</button>
      </div>
    </.form>
    """
  end

  attr :prowlarr, :any, required: true
  attr :prowlarr_status, :any, required: true
  attr :prowlarr_form, :any, required: true

  defp prowlarr_section(assigns) do
    ~H"""
    <section id="prowlarr" class="space-y-3 panel">
      <div class="flex flex-wrap items-center gap-2">
        <h2 class="font-semibold">Prowlarr</h2>
        <.prowlarr_status prowlarr={@prowlarr} status={@prowlarr_status} />
      </div>

      <.form
        for={@prowlarr_form}
        id="prowlarr-form"
        phx-submit="prowlarr-save"
        class="flex flex-wrap items-end gap-2"
      >
        <.input
          field={@prowlarr_form[:url]}
          label="Address"
          placeholder="http://prowlarr:9696"
          class="input input-sm w-72"
        />
        <.input
          type="password"
          name="prowlarr[api_key]"
          id="prowlarr_api_key"
          value=""
          label="API key"
          placeholder={
            if @prowlarr, do: "Saved: leave blank to keep it", else: "From Settings → General"
          }
          autocomplete="off"
          class="input input-sm w-72"
        />
        <button class="btn btn-sm btn-primary mb-2">
          {if @prowlarr, do: "Save", else: "Connect"}
        </button>
        <button
          :if={@prowlarr}
          type="button"
          id="prowlarr-sync"
          phx-click="prowlarr-sync"
          class="btn btn-sm btn-ghost mb-2"
        >
          Read indexers again
        </button>
        <button
          :if={@prowlarr}
          type="button"
          id="prowlarr-remove"
          phx-click="prowlarr-remove"
          data-confirm="Disconnect Prowlarr? Nothing can be searched for until it's connected again."
          class="btn btn-sm btn-ghost text-error mb-2"
        >
          Disconnect
        </button>
      </.form>
    </section>
    """
  end

  attr :indexer_editing, :any, required: true
  attr :indexers, :any, required: true
  attr :now, :any, required: true
  attr :indexer_form, :any, required: true

  defp indexers_section(assigns) do
    ~H"""
    <section id="indexers-section" class="mt-6 space-y-3 panel">
      <div class="flex flex-wrap items-center gap-2">
        <h2 class="font-semibold">Indexers</h2>
        <div :if={!@indexer_editing} class="ml-auto flex gap-1">
          <button
            :for={kind <- ~w(torznab newznab)}
            id={"indexer-new-#{kind}"}
            phx-click="indexer-new"
            phx-value-kind={kind}
            class="btn btn-sm"
          >
            <.icon name="hero-plus" class="size-4" /> {Indexer.kind_name(kind)}
          </button>
        </div>
      </div>
      <p :if={@indexers == [] and !@indexer_editing} class="text-sm text-muted">
        None yet. Connect Prowlarr above to search its indexers, or add a Torznab or Newznab
        indexer directly, as in Lidarr.
      </p>

      <div :if={@indexers != []} id="indexers" class="overflow-x-auto">
        <table class="table table-sm">
          <thead>
            <tr>
              <th>Indexer</th>
              <th>From</th>
              <th>Kind</th>
              <th>Searches by</th>
              <th>Priority</th>
              <th>Health</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={indexer <- @indexers}
              id={"indexer-#{indexer.prowlarr_id || indexer.id}"}
              class={(!indexer.enabled or !Indexer.music?(indexer)) && "text-faint"}
            >
              <td class="font-medium">{indexer.name}</td>
              <td>{Indexer.kind_name(indexer.kind)}</td>
              <td>{if indexer.protocol == "torrent", do: "Torrents", else: "Usenet"}</td>
              <td>{if indexer.music_search, do: "Artist and album", else: "Words"}</td>
              <td class="tabular-nums">{indexer.priority}</td>
              <td class="indexer-health">
                <.indexer_health indexer={indexer} now={@now} />
              </td>
              <td class="text-right whitespace-nowrap">
                <%= if Indexer.direct?(indexer) do %>
                  <button
                    phx-click="indexer-edit"
                    phx-value-id={indexer.id}
                    class="btn btn-xs btn-ghost"
                  >
                    Edit
                  </button>
                  <button
                    phx-click="indexer-delete"
                    phx-value-id={indexer.id}
                    data-confirm={"Remove #{indexer.name}?"}
                    class="btn btn-xs btn-ghost text-error"
                  >
                    Remove
                  </button>
                <% end %>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <.form
        :if={@indexer_editing}
        for={@indexer_form}
        id="indexer-form"
        phx-submit="indexer-save"
        class="space-y-2 rounded-box bg-base-200 p-4"
      >
        <h3 class="font-medium">
          {if @indexer_editing.id,
            do: "Edit #{@indexer_editing.name}",
            else: "Add a #{Indexer.kind_name(@indexer_editing.kind)} indexer"}
        </h3>
        <input type="hidden" name="indexer[kind]" value={@indexer_editing.kind} />
        <div class="grid gap-x-4 sm:grid-cols-2">
          <.input field={@indexer_form[:name]} label="Name" />
          <.input
            field={@indexer_form[:url]}
            label="Address"
            placeholder="https://indexer.example"
          />
          <.input field={@indexer_form[:api_path]} label="API path" />
          <.input
            field={@indexer_form[:api_key]}
            type="password"
            value=""
            label="API key"
            placeholder={if @indexer_editing.api_key, do: "Saved: leave blank to keep it"}
            autocomplete="off"
          />
          <.input
            field={@indexer_form[:priority]}
            type="number"
            min="1"
            max="50"
            label="Priority (1 is preferred)"
          />
        </div>
        <.input field={@indexer_form[:enabled]} type="checkbox" label="Search it" />
        <div class="flex gap-2">
          <button class="btn btn-sm btn-primary">Save</button>
          <button type="button" phx-click="indexer-cancel" class="btn btn-sm btn-ghost">
            Cancel
          </button>
        </div>
      </.form>
    </section>
    """
  end

  attr :editing, :any, required: true
  attr :clients, :any, required: true
  attr :form, :any, required: true
  attr :checking, :any, required: true
  attr :soulseek_automatic, :any, required: true

  defp clients_section(assigns) do
    ~H"""
    <section id="download-clients" class="mt-6 space-y-3 panel">
      <div class="flex flex-wrap items-center gap-2">
        <h2 class="font-semibold">Download Clients</h2>
        <div :if={!@editing} class="ml-auto flex gap-1">
          <button
            :for={kind <- DownloadClient.kinds()}
            id={"client-new-#{kind}"}
            phx-click="client-new"
            phx-value-kind={kind}
            class="btn btn-sm"
          >
            <.icon name="hero-plus" class="size-4" /> {DownloadClient.kind_name(kind)}
          </button>
        </div>
      </div>
      <p :if={@clients == [] and !@editing} class="text-sm text-muted">
        None yet. Add the one you use for torrents, Usenet, or both.
      </p>

      <ul :if={@clients != []} class="divide-y divide-base-300">
        <li
          :for={client <- @clients}
          id={"client-#{client.id}"}
          data-healthy={client.checked_at && client.problems == []}
          class="py-3"
        >
          <.client_form
            :if={@editing && @editing.id == client.id}
            form={@form}
            client={@editing}
          />
          <div :if={!(@editing && @editing.id == client.id)} class="space-y-1">
            <div class="flex flex-wrap items-center gap-2">
              <span class="font-medium">{client.name}</span>
              <span class="badge badge-ghost badge-sm">
                {DownloadClient.kind_name(client.kind)}
              </span>
              <span :if={!client.enabled} class="badge badge-sm">Off</span>
              <span class="font-mono text-xs text-muted">{client.url}</span>
              <span class="text-xs text-muted">category “{client.category}”</span>
              <div class="ml-auto flex gap-1">
                <button
                  id={"client-check-#{client.id}"}
                  phx-click="client-check"
                  phx-value-id={client.id}
                  disabled={MapSet.member?(@checking, client.id)}
                  class="btn btn-xs btn-ghost"
                >
                  Check
                </button>
                <button
                  id={"client-edit-#{client.id}"}
                  phx-click="client-edit"
                  phx-value-id={client.id}
                  class="btn btn-xs btn-ghost"
                >
                  Edit
                </button>
                <button
                  id={"client-delete-#{client.id}"}
                  phx-click="client-delete"
                  phx-value-id={client.id}
                  data-confirm={"Remove #{client.name}? Its downloads stay in it, but Cantella stops watching them."}
                  class="btn btn-xs btn-ghost text-error"
                >
                  Remove
                </button>
              </div>
            </div>
            <p :if={client.checked_at && client.problems == []} class="text-sm">
              <.icon name="hero-check-circle" class="size-4 text-success" />
              Connected{if client.version, do: ", version #{client.version}"} · checked {Format.datetime(
                client.checked_at
              )}
            </p>
            <p
              :for={problem <- client.problems}
              class="client-problem flex items-start gap-1 text-sm text-warning"
            >
              <.icon name="hero-exclamation-triangle" class="mt-0.5 size-4 shrink-0" /> {problem}
            </p>
            <p :for={mapping <- client.path_mappings} class="font-mono text-xs text-muted">
              {mapping.remote} → {mapping.local}
            </p>
          </div>
        </li>
      </ul>

      <label
        :if={Enum.any?(@clients, &(&1.kind == "slskd"))}
        class="flex items-center gap-2 text-sm"
      >
        <input
          type="checkbox"
          id="soulseek-automatic"
          class="toggle toggle-sm"
          checked={@soulseek_automatic}
          phx-click="soulseek-automatic"
          phx-value-on={to_string(!@soulseek_automatic)}
        /> Search Soulseek for Wanted albums too, not only in Manual search
      </label>

      <.client_form :if={@editing && !@editing.id} form={@form} client={@editing} />
    </section>
    """
  end

  attr :failures, :any, required: true

  defp failures_panel(assigns) do
    ~H"""
    <.panel id="failures" title="When downloads fail" class="mt-6 space-y-3">
      <p class="text-sm text-muted">
        A download that fails goes on the Blocklist and out of its client, and if it's Wanted, the
        next-best result is tried. Soulseek files that fail are asked for again up to 3 times
        first. 0 means never.
      </p>
      <.form
        for={%{}}
        id="failures-form"
        phx-submit="failures"
        class="grid gap-2 text-sm sm:grid-cols-2"
      >
        <label
          :for={
            {key, text, unit} <- [
              {"torrent_stall_hours", "A torrent with no progress for", "hours"},
              {"soulseek_queue_hours", "Soulseek: still in a user's queue after", "hours"},
              {"soulseek_idle_hours", "Soulseek: nothing arriving for", "hours"},
              {"soulseek_user_days", "Soulseek: leave out a user who failed for", "days"}
            ]
          }
          class="flex items-center gap-2"
        >
          {text}
          <input
            type="number"
            name={key}
            id={"failures-#{key}"}
            value={@failures[key]}
            min="0"
            max="720"
            class="input input-sm w-20"
          />
          {unit}
        </label>
        <div><button class="btn btn-sm">Save</button></div>
      </.form>
    </.panel>
    """
  end

  attr :import_roots, :any, required: true
  attr :roots, :any, required: true
  attr :remove_when_done, :any, required: true

  defp import_panel(assigns) do
    ~H"""
    <.panel id="import" title="Importing" class="mt-6 space-y-3">
      <p class="text-sm text-muted">
        What happens to a finished download
        <.info>
          It's checked against what it was grabbed for. A sure match is copied (torrents, which
          keep seeding) or moved (Usenet, Soulseek) into the library for its kind of audio, named
          by its Naming Pattern, tagged from MusicBrainz, and given its cover and ReplayGain.
          Anything else waits for you under Downloads. The downloaded files themselves are never
          changed. What each Storage Root holds is set on the Storage Roots page.
        </.info>
      </p>
      <form
        :for={
          {kind, label} <- [
            {"lossless", "Lossless (FLAC, ALAC) into"},
            {"lossy", "Lossy (MP3, AAC, Opus…) into"}
          ]
        }
        id={"import-#{kind}-form"}
        phx-change="import-root"
        class="flex items-center gap-2 text-sm"
      >
        <input type="hidden" name="kind" value={kind} />
        <label for={"import-#{kind}"}>{label}</label>
        <select id={"import-#{kind}"} name="root" class="select select-sm w-auto">
          <option :if={!@import_roots[kind]} value="">No Storage Root takes it</option>
          {Phoenix.HTML.Form.options_for_select(
            for(root <- @roots, Import.holds?(root, kind), do: {root.name, root.id}),
            @import_roots[kind] && @import_roots[kind].id
          )}
        </select>
      </form>
      <label class="flex items-center gap-2 text-sm">
        <input
          type="checkbox"
          id="import-remove"
          class="toggle toggle-sm"
          checked={@remove_when_done}
          phx-click="import-remove"
          phx-value-on={to_string(!@remove_when_done)}
        /> Take downloads out of their client once imported: Usenet straight away, torrents once
        they've reached the client's seeding goal and it has stopped them
      </label>
    </.panel>
    """
  end
end
