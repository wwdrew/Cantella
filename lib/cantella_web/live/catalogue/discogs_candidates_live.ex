defmodule CantellaWeb.Catalogue.DiscogsCandidatesLive do
  @moduledoc """
  Every Artist with Candidates waiting, to link to Discogs one after
  another without leaving the page. Each disappears once chosen.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents

  import CantellaWeb.DiscogsComponents
  import CantellaWeb.WorklistComponents

  alias Cantella.Discogs

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Discogs.subscribe()
    {:ok, socket |> assign(:page_title, "Match your artists to Discogs") |> init() |> load()}
  end

  defp load(socket) do
    {:ok, waiting} = Discogs.waiting(socket.assigns.current_scope)
    assign(socket, :waiting, waiting)
  end

  @impl true
  def handle_event("discogs-" <> _ = event, params, socket) do
    {kind, message} = EventHandlers.Discogs.handle(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load()}
  end

  @impl true
  def handle_info({:discogs, :changed}, socket), do: {:noreply, load(socket)}

  # One group per Artist: Discogs artists are linked one at a time.
  defp groups(waiting) do
    waiting
    |> Enum.map(fn row ->
      %{key: to_string(row.artist.id), name: row.artist.name, rows: [row]}
    end)
    |> Enum.sort_by(&String.downcase(&1.name))
  end

  # What you hold of them: albums filed under them, or else the tracks they're
  # credited on elsewhere.
  defp holdings(%{releases: 0, appears_on: [_ | _] = tracks}),
    do: ngettext("on 1 track of yours", "on %{count} tracks of yours", length(tracks))

  defp holdings(%{releases: releases}),
    do: ngettext("1 release of yours", "%{count} releases of yours", releases)

  defp status(%{search: search}) do
    cond do
      is_nil(search) or is_nil(search.searched_at) -> "Looking on Discogs…"
      search.dismissed_at || search.candidates == [] -> "Nothing found"
      true -> ngettext("1 possible match", "%{count} possible matches", length(search.candidates))
    end
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :groups, groups(assigns.waiting))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:artists} />
      <.header eyebrow="Manage" icon="hero-tag">{@page_title}</.header>

      <.help_panel
        id="discogs-candidates-help"
        steps={[
          "Click an artist to open it.",
          "Discogs has many artists with similar names. Each candidate shows how many of your releases it has: a high percentage is very likely to be the right one.",
          "If it's the right artist, press \"Yes, this is them\". If none is, press \"None of these are right\", or search again, or paste a link."
        ]}
      >
        Linking each of your artists to the right artist on Discogs is what lets Cantella show their
        full discography, so you can see what you're missing. Cantella found these artists but
        wasn't sure which Discogs artist is theirs.
      </.help_panel>

      <.empty :if={@waiting == []} id="discogs-candidates-empty">
        No Artists are waiting to be linked.
        <.link navigate={~p"/artists"} class="link">Back to Artists</.link>
      </.empty>

      <div id="discogs-waiting" class="space-y-2">
        <.artist_fold
          :for={group <- @groups}
          id={"discogs-artist-#{group.key}"}
          group={group}
          open={@open}
        >
          <:summary :let={group}>
            {holdings(hd(group.rows))} · {status(hd(group.rows))}
          </:summary>
          <.candidate_picker
            :for={row <- group.rows}
            id={"discogs-artist-#{row.artist.id}-picker"}
            artist={row.artist}
            release_count={row.releases}
            appears_on={row.appears_on}
            search={row.search}
            title={false}
            heading={false}
            collapse_tools
          />
        </.artist_fold>
      </div>
    </Layouts.app>
    """
  end
end
