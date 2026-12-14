defmodule CantellaWeb.Catalogue.AddFilesComponent do
  @moduledoc """
  Adding files that are in no album to the Release on the page: pick their
  folder and disc number, preview what's written to each file, approve.
  Tells its page when it's done, as the move panel does.
  """
  use CantellaWeb, :live_component

  import CantellaWeb.TaggingComponents, only: [tag_preview: 1]

  alias Cantella.Catalogue
  alias Cantella.Tagging.Move

  @shown 20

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
           |> assign(loaded: release.id, release: release, plan: nil, shown: @shown)
           |> assign(:params, %{"folder" => "", "disc" => "", "q" => ""})
           |> search("")}

        {:error, _} ->
          send(self(), {:move_closed, :cancelled, nil, nil})
          {:ok, socket}
      end
    end
  end

  defp search(socket, text) do
    %{scope: scope, release: release} = socket.assigns
    {:ok, folders} = Move.loose_folders(scope, release, search: text)
    assign(socket, :folders, folders)
  end

  @impl true
  def handle_event("change", %{"add" => params}, socket) do
    old = socket.assigns.params
    socket = if params["q"] != old["q"], do: search(socket, params["q"]), else: socket

    # Choosing a folder fills in the disc its name gives.
    params =
      if params["folder"] not in [nil, old["folder"]] do
        folder = Enum.find(socket.assigns.folders, &(&1.id == params["folder"]))
        Map.put(params, "disc", to_string(folder && folder.disc))
      else
        params
      end

    {:noreply, assign(socket, :params, Map.merge(old, params))}
  end

  def handle_event("preview", %{"add" => params}, socket) do
    params = Map.merge(socket.assigns.params, params)
    socket = assign(socket, :params, params)

    disc =
      case Integer.parse(String.trim(params["disc"])) do
        {n, ""} when n > 0 -> n
        _ -> nil
      end

    {:ok, plan} =
      Move.plan_add(socket.assigns.scope, socket.assigns.release, %{
        folder: params["folder"],
        disc: disc
      })

    {:noreply, assign(socket, :plan, plan)}
  end

  def handle_event("more", _params, socket),
    do: {:noreply, update(socket, :shown, &(&1 + @shown))}

  def handle_event("cancel", _params, socket) do
    send(self(), {:move_closed, :cancelled, nil, nil})
    {:noreply, socket}
  end

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, :plan, nil)}

  def handle_event("write", _params, socket) do
    %{scope: scope, release: release, plan: plan} = socket.assigns
    {:ok, _change} = Move.add(scope, release, plan)

    send(
      self(),
      {:move_closed, :moved, "#{plan.summary}: writing tags.", ~p"/releases/#{release.id}"}
    )

    {:noreply, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id="add-panel" class="panel animate-rise space-y-4">
      <div class="flex items-center justify-between gap-2">
        <h2 class="font-semibold">Add files</h2>
        <button
          id="close-add"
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
        For files that aren't in any album yet. Pick their folder, then preview the album details
        that will be written to them so they join this one.
      </p>

      <p :if={!@plan and @folders == [] and @params["q"] == ""} id="add-none" class="text-sm">
        Every file is already in an album. To bring tracks over from another album, use Move
        tracks there.
      </p>

      <.form
        :if={!@plan and (@folders != [] or @params["q"] != "")}
        for={%{}}
        id="add-form"
        phx-change="change"
        phx-submit="preview"
        phx-target={@myself}
        class="space-y-4"
      >
        <input
          type="search"
          name="add[q]"
          value={@params["q"]}
          phx-debounce="250"
          placeholder="Search folders"
          class="input w-full"
        />
        <input type="hidden" name="add[folder]" value={@params["folder"]} />
        <ul id="add-folders" class="row-list">
          <li :for={folder <- Enum.take(@folders, @shown)} class="px-3 py-2 text-sm">
            <label class="flex cursor-pointer items-center gap-3">
              <input
                type="radio"
                name="add[folder]"
                value={folder.id}
                checked={@params["folder"] == folder.id}
                class="radio radio-sm"
              />
              <span class="min-w-0 flex-1 break-all font-mono text-xs">{folder.folder}</span>
              <span class="shrink-0 text-muted">
                {ngettext("1 file", "%{count} files", folder.count)} · {folder.root}
              </span>
            </label>
          </li>
        </ul>
        <button
          :if={length(@folders) > @shown}
          type="button"
          phx-click="more"
          phx-target={@myself}
          class="link text-sm"
        >
          Show more folders
        </button>

        <div class="fieldset">
          <label for="add-disc" class="label mb-1">Which disc are they?</label>
          <input
            type="text"
            id="add-disc"
            name="add[disc]"
            value={@params["disc"]}
            inputmode="numeric"
            class="input w-24 tabular-nums"
          />
        </div>

        <div class="flex justify-end gap-2">
          <button type="button" phx-click="cancel" phx-target={@myself} class="btn btn-ghost">
            Cancel
          </button>
          <button id="preview-add" class="btn btn-primary">Preview</button>
        </div>
      </.form>

      <div :if={@plan} class="space-y-4">
        <h2 id="add-summary" class="font-semibold">{@plan.summary}</h2>
        <.tag_preview plan={@plan} target={@myself} />
      </div>
    </section>
    """
  end
end
