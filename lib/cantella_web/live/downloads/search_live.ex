defmodule CantellaWeb.Downloads.SearchLive do
  @moduledoc """
  Manual search (#119), as Lidarr's interactive search: every music
  indexer searched for one Discography entry or edition, results ranked
  by the Artist's Download Rules (#121), those the rules turn down after
  with why, and any one grabbed by hand. What it was searched for goes
  with the Download.
  """
  use CantellaWeb, :live_view

  alias Cantella.Acquisition
  alias Cantella.Acquisition.{Quality, Result, Rules}
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @target_params ~w(source type id title edition_type edition_id edition_title)

  # Free search (#122): words, with nothing to be checked against. What's
  # grabbed is identified once it's downloaded.
  @impl true
  def mount(%{"q" => query}, _session, socket) do
    socket =
      assign(socket,
        page_title: "Search: #{query}",
        artist: nil,
        query: String.trim(query),
        target: %{artist_id: nil, target_title: nil, edition_title: nil},
        params: %{},
        results: [],
        partial: [],
        sources: [],
        searching: false,
        ref: nil,
        failed: [],
        error: nil,
        grabbed: %{},
        blocked: MapSet.new(),
        grabbing: nil,
        configured: Acquisition.configured?(),
        now: DateTime.utc_now()
      )

    {:ok, if(connected?(socket) and socket.assigns.query != "", do: search(socket), else: socket)}
  end

  def mount(%{"artist" => artist_id, "title" => title} = params, _session, socket) do
    case Cantella.Catalogue.find_artist(artist_id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "That artist isn't in the catalogue.")
         |> push_navigate(to: ~p"/downloads/search")}

      artist ->
        mount_for_artist(artist, title, params, socket)
    end
  end

  defp mount_for_artist(artist, title, params, socket) do
    target = %{
      artist_id: artist.id,
      target_source: params["source"],
      target_type: params["type"],
      target_id: params["id"],
      target_title: title,
      edition_type: params["edition_type"],
      edition_id: params["edition_id"],
      edition_title: params["edition_title"]
    }

    socket =
      socket
      |> assign(
        page_title: "Search: #{title}",
        artist: artist,
        query: nil,
        target: target,
        params: Map.take(params, @target_params),
        results: [],
        partial: [],
        sources: [],
        searching: false,
        ref: nil,
        failed: [],
        error: nil,
        grabbed: %{},
        blocked: MapSet.new(),
        grabbing: nil,
        configured: Acquisition.configured?(),
        now: DateTime.utc_now()
      )

    {:ok, if(connected?(socket), do: search(socket), else: socket)}
  end

  defp search(socket) do
    scope = socket.assigns.current_scope

    terms =
      if socket.assigns.query,
        do: %{query: socket.assigns.query},
        else: %{artist: socket.assigns.artist.name, album: socket.assigns.target.target_title}

    target = socket.assigns.target

    ref = make_ref()
    pid = self()

    socket
    |> assign(
      results: [],
      partial: [],
      sources: [],
      searching: true,
      ref: ref,
      failed: [],
      error: nil
    )
    |> start_async(:search, fn ->
      case Acquisition.search(scope, terms, progress: &send(pid, {:search, ref, &1})) do
        {:ok, %{results: results} = found} ->
          # Soulseek folders are checked against the tracklist (#131).
          tracklists =
            if target.artist_id && Enum.any?(results, & &1.soulseek),
              do: Cantella.Acquisition.Tracklists.for_target(target)

          {:ok, Map.put(found, :tracklists, tracklists)}

        error ->
          error
      end
    end)
  end

  # What each source has said so far, with what it found already ranked,
  # so there's something to read while the slow ones are still asking.
  @impl true
  def handle_info({:search, ref, message}, %{assigns: %{ref: ref}} = socket) do
    {:noreply, progress(socket, message)}
  end

  def handle_info(_stale, socket), do: {:noreply, socket}

  defp progress(socket, {:sources, names}),
    do: assign(socket, :sources, Enum.map(names, &%{name: &1, status: :searching}))

  defp progress(socket, {:source, name, summary, took, found}) do
    sources =
      Enum.map(socket.assigns.sources, fn
        %{name: ^name, status: :searching} = source -> %{source | status: {summary, took}}
        source -> source
      end)

    partial = socket.assigns.partial ++ found
    target = socket.assigns.target

    judged =
      Rules.judge(
        Acquisition.arrange(partial),
        Rules.profiles(target.artist_id),
        target.edition_title,
        nil
      )

    assign(socket, sources: sources, partial: partial, results: judged)
  end

  @impl true
  def handle_event("search-again", _params, socket), do: {:noreply, search(socket)}

  def handle_event("block", %{"index" => index}, socket) do
    position = CantellaWeb.Params.int(index)

    case position && position >= 0 && Enum.at(socket.assigns.results, position) do
      %{result: result} ->
        case Cantella.Acquisition.Blocklist.block(
               socket.assigns.current_scope,
               result,
               "Blocked by hand in Manual search"
             ) do
          {:ok, _entry} ->
            {:noreply,
             socket
             |> update(:blocked, &MapSet.put(&1, Cantella.Acquisition.Blocklist.key(result)))
             |> put_flash(:info, "It won't be grabbed again. You can take it off the Blocklist.")}

          _ ->
            {:noreply, put_flash(socket, :error, "That result can't be blocked.")}
        end

      _ ->
        {:noreply, put_flash(socket, :error, "That result has gone; search again.")}
    end
  end

  def handle_event("grab", %{"index" => index}, socket) do
    position = CantellaWeb.Params.int(index)

    # The list may have changed since the button was drawn.
    case position && position >= 0 && Enum.at(socket.assigns.results, position) do
      %{result: result} ->
        scope = socket.assigns.current_scope
        target = socket.assigns.target

        {:noreply,
         socket
         |> assign(:grabbing, index)
         |> start_async({:grab, index}, fn -> Acquisition.grab(scope, result, target) end)}

      _ ->
        {:noreply, put_flash(socket, :error, "That result has gone; search again.")}
    end
  end

  @impl true
  def handle_async(:search, {:ok, {:ok, %{results: results, failed: failed} = found}}, socket) do
    target = socket.assigns.target

    judged =
      Rules.judge(
        results,
        Rules.profiles(target.artist_id),
        target.edition_title,
        found.tracklists
      )

    {:noreply,
     assign(socket,
       results: judged,
       failed: failed,
       searching: false,
       now: DateTime.utc_now()
     )}
  end

  def handle_async(:search, {:ok, {:error, message}}, socket),
    do: {:noreply, assign(socket, results: [], error: message, searching: false)}

  def handle_async(:search, {:exit, _}, socket),
    do:
      {:noreply,
       assign(socket,
         results: [],
         error: "The search stopped before it finished.",
         searching: false
       )}

  def handle_async({:grab, index}, {:ok, {:ok, download}}, socket) do
    {:noreply,
     socket
     |> assign(grabbing: nil)
     |> update(:grabbed, &Map.put(&1, index, download))
     |> put_flash(:info, "Sent “#{download.title}” to be downloaded.")}
  end

  def handle_async({:grab, _index}, {:ok, {:error, message}}, socket),
    do: {:noreply, socket |> assign(grabbing: nil) |> put_flash(:error, message)}

  def handle_async({:grab, _index}, {:exit, _}, socket),
    do: {:noreply, socket |> assign(grabbing: nil) |> put_flash(:error, "Grabbing it failed.")}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        {@target.target_title || "“#{@query}”"}
        <:subtitle>
          <%= if @artist do %>
            <.link navigate={~p"/artists/#{@artist.id}"} class="hover:underline">
              {@artist.name}
            </.link>
            <span :if={@target.edition_title}>· {@target.edition_title}</span>
            · every music indexer, best first
          <% else %>
            Every music indexer and Soulseek, for any music. What you grab is identified once it's
            downloaded; it can be imported as an Uncatalogued Release.
          <% end %>
        </:subtitle>
        <:actions>
          <.link navigate={~p"/downloads"} class="btn btn-sm btn-ghost">Queue</.link>
          <button
            id="search-again"
            phx-click="search-again"
            disabled={@searching}
            class="btn btn-sm"
          >
            Search again
          </button>
        </:actions>
      </.header>

      <p :if={!@configured} id="search-not-configured" class="mb-4 text-sm text-warning">
        <.icon name="hero-exclamation-triangle" class="size-4" />
        Connect Prowlarr and a Download Client in
        <.link navigate={~p"/settings/acquisition"} class="link">Settings → Acquisition</.link>
        to search and download.
      </p>

      <p :if={@searching and @sources == []} id="searching" class="text-sm text-subtle">
        <span class="loading loading-spinner loading-xs" /> Searching…
      </p>
      <ul :if={@sources != []} id="search-sources" class="mb-4 space-y-1 text-sm">
        <li
          :for={{source, i} <- Enum.with_index(@sources)}
          id={"source-#{i}"}
          data-status={source_state(source.status)}
          class="flex items-center gap-2"
        >
          <span :if={source.status == :searching} class="loading loading-spinner loading-xs" />
          <.icon
            :if={match?({{:ok, _}, _}, source.status)}
            name="hero-check-circle"
            class="size-4 text-success"
          />
          <.icon
            :if={match?({{:error, _}, _}, source.status)}
            name="hero-exclamation-triangle"
            class="size-4 text-warning"
          />
          <span class="font-medium">{source.name}</span>
          <span class="text-muted">{source_text(source.status)}</span>
        </li>
      </ul>
      <p :if={@error} id="search-error" class="text-sm text-error">{@error}</p>

      <p
        :for={{indexer, message} <- @failed}
        class="search-failed text-sm text-warning"
      >
        <.icon name="hero-exclamation-triangle" class="size-4" /> {indexer.name} {message}{if indexer.name !=
                                                                                                "Soulseek",
                                                                                              do:
                                                                                                ", so it's resting for a while"}.
      </p>

      <p :if={@results == [] and !@error and !@searching} id="no-results" class="text-sm text-subtle">
        No indexer has anything for it.
      </p>

      <div :if={@results != []} class="overflow-x-auto">
        <table id="results" class="table table-sm">
          <thead>
            <tr>
              <th>Title</th>
              <th>Quality</th>
              <th>From</th>
              <th class="text-right">Size</th>
              <th class="text-right">Peers</th>
              <th class="text-right">Age</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={{%{result: result} = judged, i} <- Enum.with_index(@results)}
              id={"result-#{i}"}
              data-protocol={result.protocol}
              data-ok={judged.ok}
              class={!judged.ok && "opacity-60"}
            >
              <td class="max-w-md">
                <a
                  :if={result.info_url}
                  href={result.info_url}
                  target="_blank"
                  rel="noopener noreferrer"
                  class="break-words hover:underline"
                >
                  {result.title}
                </a>
                <span :if={!result.info_url} class="break-words">{result.title}</span>
                <p :if={result.soulseek} class="soulseek-files text-xs text-muted">
                  {ngettext("1 audio file", "%{count} audio files", length(result.soulseek.files))}{if result.soulseek.others !=
                                                                                                         [],
                                                                                                       do:
                                                                                                         ", with #{Enum.join(Enum.take(result.soulseek.others, 4), ", ")}"}
                </p>
                <p :if={judged.reasons != []} class="result-rejected text-xs text-warning">
                  Not by the Download Rules: {Enum.join(judged.reasons, "; ")}
                </p>
              </td>
              <td class="whitespace-nowrap">
                <span :if={label = Quality.label(result.quality)} class="badge badge-sm">
                  {label}
                </span>
                <span :if={result.quality.log} class="badge badge-ghost badge-sm">Log</span>
                <span :if={result.quality.cue} class="badge badge-ghost badge-sm">Cue</span>
                <span
                  :if={judged.score != 0}
                  class="badge badge-ghost badge-sm"
                  title="Preferred words"
                >
                  {if judged.score > 0, do: "+"}{judged.score}
                </span>
              </td>
              <td class="whitespace-nowrap">
                <%= if result.soulseek do %>
                  <span class="soulseek-user">{result.soulseek.username}</span>
                  <span class="text-xs text-faint">Soulseek</span>
                <% else %>
                  {result.indexer}
                  <span class="text-xs text-faint">
                    {if result.protocol == "torrent", do: "Torrent", else: "Usenet"}
                  </span>
                <% end %>
              </td>
              <td class="whitespace-nowrap text-right tabular-nums">{Format.size(result.size)}</td>
              <td class="whitespace-nowrap text-right tabular-nums">
                <%= cond do %>
                  <% result.soulseek && result.soulseek.free_slot -> %>
                    <span class="text-success">Free slot</span> · {speed(result.soulseek.speed)}
                  <% result.soulseek -> %>
                    {result.soulseek.queue} queued · {speed(result.soulseek.speed)}
                  <% result.protocol == "torrent" -> %>
                    {result.seeders || 0} / {result.leechers || 0}
                  <% true -> %>
                <% end %>
              </td>
              <td class="whitespace-nowrap text-right tabular-nums">{age(result, @now)}</td>
              <td class="text-right">
                <span :if={@grabbed[to_string(i)]} class="text-success">
                  <.icon name="hero-check" class="size-4" /> Sent
                </span>
                <span
                  :if={MapSet.member?(@blocked, Cantella.Acquisition.Blocklist.key(result))}
                  id={"blocked-#{i}"}
                  class="text-xs text-subtle"
                >
                  Blocked
                </span>
                <button
                  :if={
                    !@grabbed[to_string(i)] and
                      !MapSet.member?(@blocked, Cantella.Acquisition.Blocklist.key(result)) and
                      Cantella.Authorization.can?(@current_scope, :edit_library)
                  }
                  id={"block-#{i}"}
                  phx-click="block"
                  phx-value-index={i}
                  class="btn btn-xs btn-ghost"
                  title="Never grab this result again, in any search"
                >
                  Block
                </button>
                <button
                  :if={
                    !@grabbed[to_string(i)] and
                      !MapSet.member?(@blocked, Cantella.Acquisition.Blocklist.key(result))
                  }
                  id={"grab-#{i}"}
                  phx-click="grab"
                  phx-value-index={i}
                  disabled={!is_nil(@grabbing) or @searching}
                  class="btn btn-xs btn-primary"
                  title="Send it to be downloaded"
                >
                  <span :if={@grabbing == to_string(i)} class="loading loading-spinner loading-xs" />
                  <.icon :if={@grabbing != to_string(i)} name="hero-arrow-down-tray" class="size-3" />
                  Grab
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </Layouts.app>
    """
  end

  defp source_state(:searching), do: "searching"
  defp source_state({{:ok, _}, _}), do: "done"
  defp source_state({{:error, _}, _}), do: "failed"

  defp source_text(:searching), do: "searching…"
  defp source_text({{:ok, 0}, took}), do: "nothing found · #{seconds(took)}"

  defp source_text({{:ok, count}, took}),
    do: "#{ngettext("1 result", "%{count} results", count)} · #{seconds(took)}"

  defp source_text({{:error, message}, _took}), do: message

  defp seconds(ms), do: "#{Float.round(ms / 1000, 1)}s"

  defp speed(bytes) when is_integer(bytes) and bytes > 0, do: "#{Format.size(bytes)}/s"
  defp speed(_), do: "speed unknown"

  defp age(result, now) do
    case Result.age_days(result, now) do
      nil -> nil
      0 -> "today"
      days when days < 60 -> "#{days} d"
      days when days < 730 -> "#{div(days, 30)} mo"
      days -> "#{div(days, 365)} y"
    end
  end
end
