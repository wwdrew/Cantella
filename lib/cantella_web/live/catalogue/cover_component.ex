defmodule CantellaWeb.Catalogue.CoverComponent do
  @moduledoc """
  A Release's cover, chosen in place on its page (#169, #64): every
  picture it could use in one gallery, grouped by where it lives (your
  files, your folder, your edition, found online), and the folder and the
  files picked apart. Nothing is written until the preview is approved, and
  every Artwork Change can be undone. Tells its page when it's done with
  `{:cover_closed, :written | :cancelled, message}`.
  """
  use CantellaWeb, :live_component

  import CantellaWeb.TaggingComponents, only: [tag_preview: 1]

  alias Cantella.Artwork
  alias Cantella.Artwork.Fix

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    if socket.assigns[:loaded] == assigns.release_id do
      {:ok, socket}
    else
      choices = Fix.choices(assigns.release_id)
      for %{own: own} when is_binary(own) <- choices, do: Fix.keep(assigns.release_id, own)

      {:ok,
       assign(socket,
         loaded: assigns.release_id,
         choices: choices,
         min_size: Artwork.min_size(),
         picks: %{embed: nil, folder: nil},
         plan: nil
       )}
    end
  end

  @impl true
  def handle_event("pick", %{"for" => target, "sha" => sha}, socket) do
    picks =
      case target do
        "both" -> %{embed: sha, folder: sha}
        "embed" -> %{socket.assigns.picks | embed: toggle(socket.assigns.picks.embed, sha)}
        "folder" -> %{socket.assigns.picks | folder: toggle(socket.assigns.picks.folder, sha)}
      end

    {:noreply, assign(socket, picks: picks, plan: nil)}
  end

  def handle_event("clear", _params, socket),
    do: {:noreply, assign(socket, picks: %{embed: nil, folder: nil}, plan: nil)}

  def handle_event("preview", _params, socket) do
    %{scope: scope, release_id: id, picks: picks} = socket.assigns
    {:ok, plan} = Fix.plan_picks(scope, id, picks)
    {:noreply, assign(socket, :plan, plan)}
  end

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, :plan, nil)}

  def handle_event("cancel", _params, socket) do
    send(self(), {:cover_closed, :cancelled, nil})
    {:noreply, socket}
  end

  def handle_event("write", _params, socket) do
    %{scope: scope, release_id: id, picks: picks} = socket.assigns

    case Fix.apply_picks(scope, id, picks) do
      {:ok, _change} ->
        send(
          self(),
          {:cover_closed, :written, "Writing the cover. You can undo it from Tag history."}
        )

      {:error, _} ->
        send(self(), {:cover_flash, :error, "That couldn't be done. Look at the preview again."})
    end

    {:noreply, socket}
  end

  defp toggle(current, sha), do: if(current == sha, do: nil, else: sha)

  defp sections(choices) do
    [
      {"In your files and folder", Enum.filter(choices, & &1.own)},
      {"Your edition", Enum.filter(choices, &(!&1.own and &1.tier == "edition"))},
      {"The album's usual cover", Enum.filter(choices, &(!&1.own and &1.tier == "album"))},
      {"Found online", Enum.filter(choices, &(!&1.own and &1.tier == "store"))}
    ]
    |> Enum.reject(fn {_title, list} -> list == [] end)
  end

  defp small?(choice, min), do: min(choice.width || 0, choice.height || 0) < min

  defp selected(picks, choice) do
    for {target, sha} <- picks, sha in choice.members, do: target
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id="cover-panel" class="panel animate-rise space-y-4">
      <div class="flex items-center justify-between gap-2">
        <h2 class="font-semibold">Cover</h2>
        <button
          id="close-cover"
          type="button"
          phx-click="cancel"
          phx-target={@myself}
          class="btn btn-ghost btn-xs btn-square"
          aria-label="Close"
        >
          <.icon name="hero-x-mark" class="size-4" />
        </button>
      </div>

      <p :if={@choices == []} class="text-sm text-muted">
        There's no art to choose from yet.
      </p>

      <div :if={!@plan} class="space-y-5">
        <p :if={@choices != []} class="text-sm text-muted">
          Choose what goes in the files and what goes in the folder, together or apart. Anything not
          chosen is left as it is.
        </p>

        <div :for={{title, list} <- sections(@choices)} class="space-y-2">
          <h3 class="text-xs font-semibold uppercase tracking-wider text-faint">{title}</h3>
          <div class="grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-5">
            <div
              :for={choice <- list}
              id={"cover-#{choice.sha256}"}
              class={[
                "space-y-2 rounded-box border-2 p-2 text-xs transition-colors",
                if(selected(@picks, choice) != [],
                  do: "border-primary bg-primary/5",
                  else: "border-base-300"
                )
              ]}
            >
              <img
                src={~p"/artwork/#{choice.sha256}"}
                alt={Enum.join(choice.where, ", ")}
                loading="lazy"
                class="aspect-square w-full rounded bg-base-300 object-contain"
              />
              <div class="space-y-0.5">
                <p class="font-medium tabular-nums">
                  {choice.width}×{choice.height}
                  <span :if={small?(choice, @min_size)} class="badge badge-warning badge-xs ml-1">
                    Small
                  </span>
                </p>
                <p class="truncate text-muted" title={Enum.join(choice.where, ", ")}>
                  {Enum.join(choice.where, ", ")}
                </p>
                <p class="flex flex-wrap gap-1">
                  <span :if={choice.embedded > 0} class="badge badge-ghost badge-xs">
                    In {ngettext("1 file", "%{count} files", choice.embedded)}
                  </span>
                  <span :if={choice.folder != []} class="badge badge-ghost badge-xs">
                    In folder
                  </span>
                </p>
              </div>
              <div class="flex flex-wrap gap-1">
                <button
                  :for={
                    {target, label} <- [{"embed", "Files"}, {"folder", "Folder"}, {"both", "Both"}]
                  }
                  id={"pick-#{target}-#{choice.sha256}"}
                  type="button"
                  phx-click="pick"
                  phx-target={@myself}
                  phx-value-for={target}
                  phx-value-sha={choice.sha256}
                  class={[
                    "btn btn-xs",
                    target in Enum.map(selected(@picks, choice), &to_string/1) && "btn-primary"
                  ]}
                >
                  {label}
                </button>
              </div>
            </div>
          </div>
        </div>

        <div class="flex items-center justify-end gap-2">
          <button
            :if={@picks.embed || @picks.folder}
            id="clear-cover"
            type="button"
            phx-click="clear"
            phx-target={@myself}
            class="btn btn-ghost btn-sm"
          >
            Clear
          </button>
          <button
            id="preview-cover"
            type="button"
            phx-click="preview"
            phx-target={@myself}
            disabled={!(@picks.embed || @picks.folder)}
            class="btn btn-primary btn-sm"
          >
            Preview changes
          </button>
        </div>
      </div>

      <.tag_preview :if={@plan} plan={@plan} target={@myself} />
    </section>
    """
  end
end
