defmodule CantellaWeb.Catalogue.MoveComponent do
  @moduledoc """
  Moving tracks to another Release in place on the page (ADR-0009, #169):
  tick tracks (every one is a merge), optionally only one file type, pick
  an existing Release or a new one, then preview what's written to each
  file. Tells its page when it's done with
  `{:move_closed, :moved | :cancelled, message, path}`: `path` is where
  to look next (after a merge, the destination).
  """
  use CantellaWeb, :live_component

  import CantellaWeb.TaggingComponents, only: [tag_preview: 1]

  alias Cantella.Catalogue
  alias Cantella.Tagging.Move
  alias CantellaWeb.Format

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
           |> assign(:loaded, release.id)
           |> assign(:release, release)
           |> assign(:copies, Catalogue.copies(release))
           |> assign(:plan, nil)
           |> assign(:params, initial_params(release))
           |> search("")}

        {:error, _} ->
          send(self(), {:move_closed, :cancelled, nil, nil})
          {:ok, socket}
      end
    end
  end

  defp initial_params(release) do
    %{
      "tracks" => [],
      "type" => "",
      "q" => "",
      "to" => "",
      "disc" => "",
      "discs" => %{},
      "album" => release.title,
      "album_artist" => (release.artist && release.artist.name) || "",
      "date" => release.date || ""
    }
  end

  defp search(socket, text) do
    {:ok, choices} =
      Catalogue.choose_releases(socket.assigns.scope, text,
        artist_id: socket.assigns.release.artist_id,
        except: socket.assigns.release.id
      )

    assign(socket, :choices, choices)
  end

  @impl true
  def handle_event("change", %{"move" => params}, socket) do
    params = tracks(params)

    socket =
      if params["q"] != socket.assigns.params["q"], do: search(socket, params["q"]), else: socket

    {:noreply, assign(socket, :params, Map.merge(socket.assigns.params, params))}
  end

  def handle_event("all", _params, socket) do
    ids = Enum.map(socket.assigns.release.tracks, & &1.id)
    {:noreply, update(socket, :params, &Map.put(&1, "tracks", ids))}
  end

  def handle_event("preview", %{"move" => params}, socket) do
    params = Map.merge(socket.assigns.params, tracks(params))
    socket = assign(socket, :params, params)
    {:noreply, preview(socket)}
  end

  # A new Release that matches another one: move into that one instead.
  def handle_event("use-joined", %{"id" => id}, socket) do
    socket =
      socket
      |> update(:params, &Map.merge(&1, %{"to" => id, "q" => ""}))
      |> search("")
      |> then(fn socket ->
        if Enum.any?(socket.assigns.choices, &(&1.id == id)),
          do: socket,
          else: update(socket, :choices, &(&1 ++ [chosen(socket, id)]))
      end)

    {:noreply, preview(socket)}
  end

  def handle_event("cancel", _params, socket) do
    send(self(), {:move_closed, :cancelled, nil, nil})
    {:noreply, socket}
  end

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, :plan, nil)}

  def handle_event("write", _params, socket) do
    %{scope: scope, release: release, plan: plan} = socket.assigns
    {:ok, _change} = Move.create(scope, release, plan)

    # After a merge the source is emptied, so follow the tracks there.
    to =
      if plan.merge,
        do: ~p"/releases/#{plan.destination.id}",
        else: ~p"/releases/#{release.id}"

    send(self(), {:move_closed, :moved, "#{plan.summary}: writing tags.", to})
    {:noreply, socket}
  end

  defp tracks(params),
    do: Map.put(params, "tracks", Enum.reject(params["tracks"] || [], &(&1 == "")))

  defp preview(socket) do
    %{params: params, release: release, copies: copies, scope: scope} = socket.assigns

    destination =
      if params["to"] == "new",
        do:
          {:new,
           %{
             album: params["album"],
             album_artist: params["album_artist"],
             date: params["date"],
             compilation: release.compilation
           }},
        else: {:release, params["to"]}

    file_type =
      case Integer.parse(params["type"] || "") do
        {i, ""} -> Enum.at(copies, i).type
        _ -> nil
      end

    disc =
      case {params["to"], source_discs(release)} do
        {"new", _} -> nil
        {_, [_, _ | _]} -> disc_map(params["discs"])
        {_, _} -> single_disc(params["disc"])
      end

    if params["to"] in ["", nil] do
      send(self(), {:move_flash, :error, "Choose where to move the tracks."})
      socket
    else
      {:ok, plan} =
        Move.plan(scope, release, %{
          track_ids: params["tracks"],
          file_type: file_type,
          destination: destination,
          disc: disc
        })

      assign(socket, :plan, plan)
    end
  end

  # The discs the source's tracks are on, in order.
  defp source_discs(release),
    do: release.tracks |> Enum.map(&(&1.disc_number || 1)) |> Enum.uniq() |> Enum.sort()

  defp single_disc(text) do
    case Integer.parse(String.trim(text || "")) do
      {n, ""} when n > 0 -> n
      _ -> nil
    end
  end

  # %{"1" => "12"} becomes %{1 => 12}; blanks keep their disc.
  defp disc_map(discs) do
    for {from, to} <- discs || %{},
        {from, ""} <- [Integer.parse(from)],
        to = single_disc(to),
        to != nil,
        into: %{},
        do: {from, to}
  end

  defp chosen(socket, id) do
    {:ok, release} = Catalogue.get_release(socket.assigns.scope, id)
    %{release | track_count: length(release.tracks)}
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :source_discs, source_discs(assigns.release))

    ~H"""
    <section id="move-panel" class="panel animate-rise space-y-4">
      <div class="flex items-center justify-between gap-2">
        <h2 class="font-semibold">Move tracks</h2>
        <button
          id="close-move"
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
        Fix tracks grouped into the wrong Release. The destination's album, album artist, date and
        MusicBrainz album IDs are written to the files you move; track titles stay as they are.
        Tick every track to merge this Release into another.
      </p>

      <.form
        :if={!@plan}
        for={%{}}
        id="move-form"
        phx-change="change"
        phx-submit="preview"
        phx-target={@myself}
        class="space-y-6"
      >
        <section>
          <div class="mb-2 flex items-center gap-2">
            <h2 class="font-semibold">Tracks</h2>
            <button
              type="button"
              id="select-all"
              phx-click="all"
              phx-target={@myself}
              class="btn btn-xs btn-ghost"
            >
              Select all
            </button>
          </div>
          <input type="hidden" name="move[tracks][]" value="" />
          <ul class="row-list">
            <li :for={track <- @release.tracks} class="px-3 py-1.5 text-sm">
              <label class="flex cursor-pointer items-center gap-3">
                <input
                  type="checkbox"
                  name="move[tracks][]"
                  value={track.id}
                  id={"move-track-#{track.id}"}
                  checked={track.id in @params["tracks"]}
                  class="checkbox checkbox-sm"
                />
                <span class="w-10 shrink-0 text-right tabular-nums text-faint">
                  {if track.disc_number > 1, do: "#{track.disc_number}-"}{track.track_number}
                </span>
                <span class="min-w-0 flex-1 truncate">{track.title}</span>
              </label>
            </li>
          </ul>
        </section>

        <section :if={length(@copies) > 1} class="fieldset">
          <label for="move-type" class="label mb-1">Which files</label>
          <select id="move-type" name="move[type]" class="select w-full sm:w-80">
            <option value="" selected={@params["type"] == ""}>Every Copy</option>
            <option
              :for={{copy, i} <- Enum.with_index(@copies)}
              value={i}
              selected={@params["type"] == to_string(i)}
            >
              Only the {Format.file_type(copy.type)} files
            </option>
          </select>
        </section>

        <section>
          <h2 class="mb-2 font-semibold">Move to</h2>
          <input
            type="search"
            id="move-search"
            name="move[q]"
            value={@params["q"]}
            phx-debounce="250"
            placeholder="Search Releases by title or artist"
            class="input mb-2 w-full"
          />
          <ul id="move-choices" class="row-list">
            <li :for={choice <- @choices} class="px-3 py-2 text-sm">
              <label class="flex cursor-pointer items-center gap-3">
                <input
                  type="radio"
                  name="move[to]"
                  value={choice.id}
                  id={"move-to-#{choice.id}"}
                  checked={@params["to"] == choice.id}
                  class="radio radio-sm"
                />
                <span class="min-w-0 flex-1">
                  <span class="font-medium">{choice.title}</span>
                  <span class="text-muted">
                    · {(choice.artist && choice.artist.name) || "Unknown artist"}
                    <span :if={choice.year}>· {choice.year}</span>
                    · {ngettext("1 track", "%{count} tracks", choice.track_count)}
                  </span>
                </span>
                <span class="flex shrink-0 gap-1">
                  <span :for={type <- choice.file_types} class="badge badge-ghost badge-sm">
                    {Format.file_type(type)}
                  </span>
                </span>
              </label>
            </li>
            <li class="px-3 py-2 text-sm">
              <label class="flex cursor-pointer items-center gap-3">
                <input
                  type="radio"
                  name="move[to]"
                  value="new"
                  id="move-to-new"
                  checked={@params["to"] == "new"}
                  class="radio radio-sm"
                />
                <span class="font-medium">New Release…</span>
              </label>
            </li>
          </ul>
        </section>

        <section :if={@params["to"] == "new"} id="new-release" class="grid gap-x-4 sm:grid-cols-3">
          <div class="fieldset">
            <label for="move-album" class="label mb-1">Title</label>
            <input
              type="text"
              id="move-album"
              name="move[album]"
              value={@params["album"]}
              class="input w-full"
            />
          </div>
          <div class="fieldset">
            <label for="move-album-artist" class="label mb-1">Album artist</label>
            <input
              type="text"
              id="move-album-artist"
              name="move[album_artist]"
              value={@params["album_artist"]}
              class="input w-full"
            />
          </div>
          <div class="fieldset">
            <label for="move-date" class="label mb-1">Release date</label>
            <input
              type="text"
              id="move-date"
              name="move[date]"
              value={@params["date"]}
              placeholder="2010 or 2010-01-25"
              class="input w-full"
            />
          </div>
        </section>

        <section
          :if={@params["to"] not in ["", "new"] and length(@source_discs) > 1}
          id="move-discs"
          class="fieldset"
        >
          <span class="label mb-1">
            Which discs should they be? (leave blank to keep a disc's number)
          </span>
          <ul class="row-list">
            <li :for={n <- @source_discs} class="flex items-center gap-3 px-3 py-2 text-sm">
              <label for={"move-disc-#{n}"} class="flex-1">Disc {n} here becomes disc</label>
              <input
                type="text"
                id={"move-disc-#{n}"}
                name={"move[discs][#{n}]"}
                value={@params["discs"][to_string(n)]}
                inputmode="numeric"
                class="input input-sm w-20 tabular-nums"
              />
            </li>
          </ul>
        </section>

        <section
          :if={@params["to"] not in ["", "new"] and length(@source_discs) <= 1}
          class="fieldset"
        >
          <label for="move-disc" class="label mb-1">Put them on disc (optional)</label>
          <input
            type="text"
            id="move-disc"
            name="move[disc]"
            value={@params["disc"]}
            inputmode="numeric"
            class="input w-24 tabular-nums"
          />
        </section>

        <div class="flex justify-end gap-2">
          <button
            id="cancel-move"
            type="button"
            phx-click="cancel"
            phx-target={@myself}
            class="btn btn-ghost"
          >
            Cancel
          </button>
          <button id="preview-move" class="btn btn-primary">Preview</button>
        </div>
      </.form>

      <div :if={@plan} class="space-y-4">
        <h2 id="move-summary" class="font-semibold">{@plan.summary}</h2>
        <div :if={@plan.joins} id="move-joins" class="alert alert-info text-sm">
          <.icon name="hero-information-circle" class="size-5" />
          <span>
            These will join <strong>{@plan.joins.title}</strong>
            <span :if={@plan.joins.artist}>by {@plan.joins.artist.name}</span>, which already exists.
          </span>
          <button
            id="use-joined"
            phx-click="use-joined"
            phx-target={@myself}
            phx-value-id={@plan.joins.id}
            class="btn btn-xs"
          >
            Move into it instead
          </button>
        </div>
        <.tag_preview plan={@plan} target={@myself} />
      </div>
    </section>
    """
  end
end
