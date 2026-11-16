defmodule SongOrbitWeb.Tagging.TagChangeLive do
  @moduledoc """
  One Tag Change: what it did to each file (field by field), which files
  don't have it yet, and Undo, previewed before anything is written.
  """
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.TaggingComponents

  alias SongOrbit.{Authorization, Repo, Tagging}
  alias SongOrbit.Tagging.{Revert, TagChange}
  alias SongOrbitWeb.Format

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Ecto.UUID.cast(id) do
      {:ok, id} when is_binary(id) ->
        case Repo.get(TagChange, id) do
          nil ->
            {:ok, not_found(socket)}

          change ->
            if connected?(socket) && change.release_id, do: Tagging.subscribe(change.release_id)
            {:ok, socket |> assign(:plan, nil) |> load(change.id)}
        end

      :error ->
        {:ok, not_found(socket)}
    end
  end

  defp not_found(socket) do
    socket
    |> put_flash(:error, "That Tag Change doesn't exist.")
    |> push_navigate(to: ~p"/tags/history")
  end

  defp load(socket, id) do
    change = Tagging.get_change!(id)

    socket
    |> assign(:page_title, change.summary)
    |> assign(:change, change)
    |> assign(:unwritten, Tagging.unwritten(tag_change_id: id))
  end

  # Undo from a Release page's banner opens straight on its preview.
  @impl true
  def handle_params(%{"undo" => _}, _uri, %{assigns: %{change: %{status: :completed}}} = socket) do
    %{current_scope: scope, change: change} = socket.assigns

    if Authorization.can?(scope, :edit_library) do
      {:ok, plan} = Revert.plan(scope, {:change, change.id}, {:undo, change.id})
      {:noreply, assign(socket, :plan, plan)}
    else
      {:noreply, socket}
    end
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  @impl true
  def handle_info({:tag_change, _change}, socket),
    do: {:noreply, load(socket, socket.assigns.change.id)}

  @impl true
  def handle_event("undo", _params, socket) do
    %{current_scope: scope, change: change} = socket.assigns
    {:ok, plan} = Revert.plan(scope, {:change, change.id}, {:undo, change.id})
    {:noreply, assign(socket, :plan, plan)}
  end

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, :plan, nil)}

  def handle_event("write", _params, socket) do
    %{current_scope: scope, change: change, plan: plan} = socket.assigns
    {:ok, undo} = Revert.create(scope, {:change, change.id}, plan)

    {:noreply,
     socket
     |> put_flash(:info, "#{plan.summary}: writing #{length(plan.files)} files.")
     |> push_navigate(to: ~p"/tags/changes/#{undo.id}")}
  end

  def handle_event(event, %{"ids" => ids}, socket)
      when event in ["write-unwritten", "discard-unwritten"] do
    message = handle_unwritten(event, ids, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(:info, message) |> load(socket.assigns.change.id)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.link navigate={~p"/tags/history"} class="text-sm text-base-content/70 hover:underline">
        ← Tag History
      </.link>
      <.header>
        {@change.summary}
        <:subtitle>
          <.change_kind change={@change} /> {Format.datetime(@change.inserted_at)} · {if @change.kind ==
                                                                                           :outside_edit,
                                                                                         do:
                                                                                           "outside SongOrbit",
                                                                                         else:
                                                                                           (@change.user &&
                                                                                              @change.user.username) ||
                                                                                             "SongOrbit"}
          <.link :if={@change.release_id} navigate={~p"/releases/#{@change.release_id}"} class="link">
            · the Release
          </.link>
        </:subtitle>
        <:actions :if={
          Authorization.can?(@current_scope, :edit_library) and !@plan and
            @change.status == :completed
        }>
          <button id="undo-this-change" phx-click="undo" class="btn btn-sm">
            <.icon name="hero-arrow-uturn-left" class="size-4" /> Undo this change
          </button>
        </:actions>
      </.header>

      <.tag_preview :if={@plan} plan={@plan} />

      <div :if={!@plan} class="space-y-4">
        <.unwritten_changes
          id="unwritten"
          unwritten={@unwritten}
          can_edit={Authorization.can?(@current_scope, :edit_library)}
        />

        <ul
          :if={(@change.details || %{})["folder"] not in [nil, []]}
          id="change-folder"
          class="divide-y divide-base-300 rounded-box border border-base-300"
        >
          <li
            :for={step <- @change.details["folder"]}
            data-status={step["status"] || "pending"}
            class="px-4 py-2 text-sm"
          >
            <p class="flex flex-wrap items-center gap-2">
              <span class="font-mono text-xs">{step["path"]}</span>
              <span class={["badge badge-xs", step_class(step["status"])]}>
                {step["status"] || "pending"}
              </span>
              <span :if={step["error"]} class="text-xs text-warning">{step["error"]}</span>
            </p>
            <p class="mt-1 text-base-content/70">
              {cond do
                step["from"] == nil -> "Folder image written"
                step["to"] == nil -> "Folder image removed (SongOrbit kept a copy)"
                true -> "Folder image replaced (SongOrbit kept the old one)"
              end}
            </p>
          </li>
        </ul>

        <ul id="change-files" class="divide-y divide-base-300 rounded-box border border-base-300">
          <li
            :for={cf <- @change.files}
            id={"change-file-#{cf.id}"}
            data-status={cf.status}
            class="px-4 py-2 text-sm"
          >
            <p class="flex flex-wrap items-center gap-2">
              <.link
                navigate={~p"/library/files/#{cf.audio_file_id}"}
                class="font-mono text-xs hover:underline"
              >
                {cf.audio_file.relative_path}
              </.link>
              <span class={["badge badge-xs", status_class(cf.status)]}>{cf.status}</span>
              <span :if={cf.error} class="text-xs text-warning">{cf.error}</span>
            </p>
            <p :if={cf.restore_snapshot_id} class="mt-1 text-base-content/70">
              Went back exactly to a Tag Snapshot.
            </p>
            <p :if={cf.fields == %{} and !cf.restore_snapshot_id} class="mt-1 text-base-content/70">
              Only tags SongOrbit doesn't edit changed.
            </p>
            <dl :if={cf.fields != %{}} class="mt-1 grid grid-cols-[9rem_1fr] gap-x-3 gap-y-0.5">
              <%= for {field, %{"old" => old, "new" => new}} <- Enum.sort_by(cf.fields, &field_order(elem(&1, 0))) do %>
                <dt class="capitalize text-base-content/60">
                  {Tagging.label(String.to_existing_atom(field))}
                </dt>
                <dd>
                  <span class="text-base-content/50 line-through">{old || "(none)"}</span>
                  → <span class="font-medium">{new || "(removed)"}</span>
                </dd>
              <% end %>
            </dl>
          </li>
        </ul>
      </div>
    </Layouts.app>
    """
  end

  defp step_class("done"), do: "badge-success"
  defp step_class("failed"), do: "badge-warning"
  defp step_class(_status), do: "badge-ghost"

  defp status_class(:written), do: "badge-success"
  defp status_class(status) when status in [:unwritten, :conflict], do: "badge-warning"
  defp status_class(_status), do: "badge-ghost"

  defp field_order(field) do
    atom = String.to_existing_atom(field)
    Enum.find_index(Tagging.fields(), &(&1 == atom))
  end
end
