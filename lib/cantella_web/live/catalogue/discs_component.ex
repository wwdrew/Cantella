defmodule CantellaWeb.Catalogue.DiscsComponent do
  @moduledoc """
  Renumbering a Release's discs: one box per disc holding its number, so
  "disc 9 and 10" becomes "disc 12 and 13" in one go. Previews what's
  written to each file, then approves. Tells its page when it's done, as
  the move panel does.
  """
  use CantellaWeb, :live_component

  import CantellaWeb.TaggingComponents, only: [tag_preview: 1]

  alias Cantella.Catalogue
  alias Cantella.Tagging

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    if socket.assigns[:loaded] == assigns.release_id do
      {:ok, socket}
    else
      case Catalogue.get_release(assigns.scope, assigns.release_id) do
        {:ok, release} ->
          discs = discs(release)

          {:ok,
           socket
           |> assign(loaded: release.id, release: release, discs: discs, plan: nil)
           |> assign(:params, Map.new(discs, fn {n, _count} -> {to_string(n), to_string(n)} end))}

        {:error, _} ->
          send(self(), {:move_closed, :cancelled, nil, nil})
          {:ok, socket}
      end
    end
  end

  # [{disc, track count}], in order.
  defp discs(release) do
    release.tracks
    |> Enum.frequencies_by(&(&1.disc_number || 1))
    |> Enum.sort()
  end

  @impl true
  def handle_event("change", %{"discs" => params}, socket),
    do: {:noreply, assign(socket, :params, Map.merge(socket.assigns.params, params))}

  def handle_event("preview", %{"discs" => params}, socket) do
    params = Map.merge(socket.assigns.params, params)
    socket = assign(socket, :params, params)

    case targets(socket.assigns.discs, params) do
      {:ok, map} ->
        %{scope: scope, release: release} = socket.assigns

        tracks =
          for track <- release.tracks,
              to = map[track.disc_number || 1],
              to != (track.disc_number || 1),
              into: %{},
              do: {track.id, %{disc: to}}

        if tracks == %{} do
          send(self(), {:move_flash, :error, "Those are the numbers the discs already have."})
          {:noreply, socket}
        else
          {:ok, plan} = Tagging.plan(scope, release, %{release: %{}, tracks: tracks})
          {:noreply, assign(socket, :plan, plan)}
        end

      {:error, message} ->
        send(self(), {:move_flash, :error, message})
        {:noreply, socket}
    end
  end

  def handle_event("cancel", _params, socket) do
    send(self(), {:move_closed, :cancelled, nil, nil})
    {:noreply, socket}
  end

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, :plan, nil)}

  def handle_event("write", _params, socket) do
    %{scope: scope, release: release, plan: plan} = socket.assigns
    {:ok, _change} = Tagging.create_change(scope, release, plan)

    send(
      self(),
      {:move_closed, :moved, "Renumbering discs: writing tags to #{length(plan.files)} files.",
       ~p"/releases/#{release.id}"}
    )

    {:noreply, socket}
  end

  # Each disc's new number; two discs can't share one.
  defp targets(discs, params) do
    parsed =
      for {n, _count} <- discs do
        case Integer.parse(String.trim(params[to_string(n)] || "")) do
          {to, ""} when to > 0 -> {n, to}
          _ -> {n, nil}
        end
      end

    cond do
      Enum.any?(parsed, fn {_n, to} -> is_nil(to) end) ->
        {:error, "Every disc needs a number, like 12."}

      length(Enum.uniq_by(parsed, &elem(&1, 1))) != length(parsed) ->
        {:error, "Two discs can't have the same number."}

      true ->
        {:ok, Map.new(parsed)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id="discs-panel" class="panel animate-rise space-y-4">
      <div class="flex items-center justify-between gap-2">
        <h2 class="font-semibold">Renumber discs</h2>
        <button
          id="close-discs"
          type="button"
          phx-click="cancel"
          phx-target={@myself}
          class="btn btn-ghost btn-xs btn-square"
          aria-label="Close"
        >
          <.icon name="hero-x-mark" class="size-4" />
        </button>
      </div>

      <.form
        :if={!@plan}
        for={%{}}
        id="discs-form"
        phx-change="change"
        phx-submit="preview"
        phx-target={@myself}
        class="space-y-4"
      >
        <p class="text-sm text-muted">
          Change the number of any disc below. You'll see what's written to each file before anything
          changes.
        </p>
        <ul class="row-list">
          <li :for={{n, count} <- @discs} class="flex items-center gap-3 px-3 py-2 text-sm">
            <span class="w-20">Disc {n}</span>
            <span class="text-muted">{ngettext("1 track", "%{count} tracks", count)}</span>
            <span class="flex-1"></span>
            <label for={"renumber-disc-#{n}"} class="text-muted">becomes disc</label>
            <input
              type="text"
              id={"renumber-disc-#{n}"}
              name={"discs[#{n}]"}
              value={@params[to_string(n)]}
              inputmode="numeric"
              class="input input-sm w-20 tabular-nums"
            />
          </li>
        </ul>
        <div class="flex justify-end gap-2">
          <button type="button" phx-click="cancel" phx-target={@myself} class="btn btn-ghost">
            Cancel
          </button>
          <button id="preview-discs" class="btn btn-primary">Preview</button>
        </div>
      </.form>

      <div :if={@plan} class="space-y-4">
        <.tag_preview plan={@plan} target={@myself} />
      </div>
    </section>
    """
  end
end
