defmodule CantellaWeb.Catalogue.SuggestedValuesLive do
  @moduledoc """
  Every Release with Suggested values waiting, and every pair of Releases
  a source lists as one album, to work through on one page.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents
  import CantellaWeb.ReleaseComponents, only: [change_status: 1]

  import CantellaWeb.SuggestionComponents
  import CantellaWeb.WorklistComponents

  import CantellaWeb.Recall

  alias Cantella.{Discogs, MusicBrainz, Suggestions, Tagging}
  alias Cantella.Catalogue.Grouping

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Discogs.subscribe()
      MusicBrainz.subscribe()
      Cantella.AcoustID.subscribe()
      Grouping.subscribe()
    end

    {:ok,
     socket
     # `writing`: each Release written from here, with its row as it was.
     |> assign(page_title: "Suggested values", previewing: nil, writing: %{})
     |> init()
     |> load(&recall_page/4)}
  end

  # `fill` is `recall_page/4` as the page opens and `recompute_page/4` after.
  defp load(socket, fill \\ &recompute_page/4) do
    scope = socket.assigns.current_scope
    fill.(socket, {:suggested, scope.user.id}, fn -> waiting(scope) end, &assign/2)
  end

  defp waiting(scope) do
    {:ok, waiting} = Suggestions.waiting(scope)
    %{waiting: waiting, grouping: Suggestions.grouping()}
  end

  @impl true
  def handle_event("suggestions-" <> _ = event, params, socket) do
    case EventHandlers.Suggestion.handle(event, params, socket.assigns.current_scope) do
      {:preview, release_id, wanted} ->
        {:noreply, assign(socket, :previewing, {release_id, wanted})}

      {kind, message} ->
        {:noreply, socket |> assign(:previewing, nil) |> put_flash(kind, message) |> load()}
    end
  end

  @impl true
  def handle_info({:preview_closed, message}, socket) do
    previewed = socket.assigns.previewing
    socket = assign(socket, :previewing, nil)

    # Written: follow it, and look again.
    if message,
      do: {:noreply, socket |> follow(previewed) |> put_flash(:info, message) |> load()},
      else: {:noreply, socket}
  end

  def handle_info({:tag_change, %{release_id: id} = change}, socket)
      when is_map_key(socket.assigns.writing, id) do
    socket = update(socket, :writing, &put_in(&1[id].change, Tagging.latest_change(id)))

    if change.status == :completed,
      do: {:noreply, load(socket)},
      else: {:noreply, socket}
  end

  def handle_info({:tag_change, _change}, socket), do: {:noreply, socket}

  def handle_info({:editor_flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  def handle_info({:discogs, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:musicbrainz, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:acoustid, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:release_groups, :changed}, socket), do: {:noreply, load(socket)}

  # Keeps a written Release on the page, showing how the writing goes.
  defp follow(socket, {release_id, _wanted}) do
    row = Enum.find(socket.assigns.waiting, &(&1.release.id == release_id))

    if row do
      if not is_map_key(socket.assigns.writing, release_id), do: Tagging.subscribe(release_id)
      written = %{row: row, change: Tagging.latest_change(release_id)}
      update(socket, :writing, &Map.put(&1, release_id, written))
    else
      socket
    end
  end

  defp follow(socket, nil), do: socket

  # A written Release with nothing left to suggest stays, to show it's done.
  defp rows(waiting, writing) do
    listed = MapSet.new(waiting, & &1.release.id)

    waiting ++
      for {id, %{row: row}} <- writing,
          not MapSet.member?(listed, id),
          do: Map.put(row, :done?, true)
  end

  defp running?(%{change: %{status: status}}), do: status in [:pending, :running]
  defp running?(_), do: false

  # Each Artist's Releases with values waiting, and the pairs of their
  # Releases that sources list as one album.
  defp artists(waiting, grouping) do
    (Enum.map(waiting, &Map.put(&1, :kind, :values)) ++
       Enum.map(grouping, fn pair ->
         %{kind: :pair, pair: pair, release: elem(pair.releases, 0)}
       end))
    |> by_artist()
    |> Enum.map(fn group -> %{group | rows: Enum.sort_by(group.rows, & &1.release.title)} end)
  end

  defp preview_of({release_id, wanted}, release_id), do: wanted
  defp preview_of(_previewing, _release_id), do: nil

  defp pair_id(pair),
    do: "#{elem(pair.releases, 0).id}-#{elem(pair.releases, 1).id}"

  @impl true
  def handle_async(:recall_page, {:ok, value}, socket),
    do: {:noreply, refreshed_page(socket, value, &assign/2)}

  def handle_async(:recall_page, {:exit, _}, socket), do: {:noreply, socket}

  @impl true
  def render(%{ready?: false} = assigns) do
    ~H"""
    <.loading_page flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]} />
    """
  end

  def render(assigns) do
    assigns =
      assign(assigns, :artists, artists(rows(assigns.waiting, assigns.writing), assigns.grouping))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:suggestions} />
      <.header eyebrow="Manage" icon="hero-tag">Suggested values</.header>

      <.help_panel
        id="suggestions-help"
        steps={[
          "Click an artist to open it.",
          "Each line shows a tag that is empty or different in your files, and what Discogs or MusicBrainz say it should be.",
          "Tick the ones you want, then press \"Preview writing the ticked ones\". You'll see exactly what changes before anything is written.",
          "Don't agree with a suggestion? Press \"Keep mine\" and it stops being suggested."
        ]}
      >
        Discogs and MusicBrainz know things your files might not, such as the label, the year or the
        catalogue number. Here Cantella lines them up against your tags. Where it notices that two
        of your releases are really the same album, it asks you that too.
      </.help_panel>

      <.empty :if={@artists == []} id="suggested-values-empty">
        Nothing to suggest. <.link navigate={~p"/releases"} class="link">Back to Releases</.link>
      </.empty>

      <div class="space-y-2">
        <.artist_fold
          :for={artist <- @artists}
          id={"suggestions-artist-#{artist.key}"}
          group={artist}
          open={@open}
        >
          <:summary :let={group}>
            {ngettext("1 release to look at", "%{count} releases to look at", length(group.rows))}
            <span :if={count(group, &(&1.kind == :values)) > 0}>
              · {ngettext(
                "1 with suggested values",
                "%{count} with suggested values",
                count(group, &(&1.kind == :values))
              )}
            </span>
            <span :if={count(group, &(&1.kind == :pair)) > 0}>
              · {ngettext(
                "1 maybe the same album",
                "%{count} maybe the same album",
                count(group, &(&1.kind == :pair))
              )}
            </span>
          </:summary>

          <%= for row <- artist.rows do %>
            <.item_fold
              :if={row.kind == :values}
              id={"suggested-item-#{row.release.id}"}
              key={"values-#{row.release.id}"}
              folded={@folded}
            >
              <:header>
                <span class="font-medium">{row.release.title}</span>
                <span class="text-xs text-muted">
                  {CantellaWeb.CatalogueComponents.edition_line(row.release)}
                </span>
                <span class="ml-auto text-xs text-muted">
                  {ngettext(
                    "1 suggestion",
                    "%{count} suggestions",
                    length(row.suggestions) + Enum.sum(Enum.map(row.tracks, &length(&1.changes)))
                  )}
                </span>
              </:header>
              <.change_status
                :if={@writing[row.release.id]}
                id={"writing-#{row.release.id}"}
                change={@writing[row.release.id].change}
              />
              <.suggested_values
                :if={!row[:done?] and !running?(@writing[row.release.id])}
                id={"suggested-#{row.release.id}"}
                release={row.release}
                suggestions={row.suggestions}
                tracks={row.tracks}
                title={false}
                heading={false}
                scope={@current_scope}
                preview={preview_of(@previewing, row.release.id)}
              />
            </.item_fold>
            <.grouping_suggestion
              :if={row.kind == :pair}
              id={"grouping-suggestion-#{pair_id(row.pair)}"}
              pair={row.pair}
            />
          <% end %>
        </.artist_fold>
      </div>
    </Layouts.app>
    """
  end
end
