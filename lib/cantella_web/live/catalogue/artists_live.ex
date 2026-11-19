defmodule CantellaWeb.Catalogue.ArtistsLive do
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents

  alias Cantella.Catalogue

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    %{candidates: %{count: waiting}} = Cantella.Discogs.attention(socket.assigns.current_scope)
    {:ok, socket |> assign(:page_title, "Artists") |> assign(:discogs_waiting, waiting)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:ok, result} =
      Catalogue.list_artists(socket.assigns.current_scope, page: page_param(params))

    scores =
      Cantella.Discogs.Checklist.scores(
        socket.assigns.current_scope,
        Enum.map(result.entries, & &1.artist.id)
      )

    {:noreply, socket |> assign(result) |> assign(:scores, scores)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Browse" icon="hero-user-group">
        Artists
        <:subtitle>{ngettext("1 Artist", "%{count} Artists", @total)}</:subtitle>
        <:actions :if={@discogs_waiting > 0}>
          <.link navigate={~p"/artists/discogs"} id="link-to-discogs" class="btn btn-sm">
            <.icon name="hero-link" class="size-4" />
            {ngettext(
              "Link 1 Artist to Discogs",
              "Link %{count} Artists to Discogs",
              @discogs_waiting
            )}
          </.link>
        </:actions>
      </.header>

      <p :if={@total == 0} id="artists-empty" class="text-sm text-subtle">
        No Artists yet. They're built from your files' tags after each Scan.
      </p>

      <.cover_grid id="artists">
        <.link
          :for={%{artist: artist, releases: releases, artwork_hash: hash} <- @entries}
          navigate={~p"/artists/#{artist.id}"}
          class="group block min-w-0"
        >
          <.cover hash={hash} alt={artist.name} class="rounded-full" />
          <p class="mt-2 truncate text-center text-sm font-medium group-hover:underline">
            {artist.name}
          </p>
          <p class="text-center text-xs text-muted">
            {if releases > 0,
              do: ngettext("1 Release", "%{count} Releases", releases),
              else: "Appears on Releases"}
          </p>
          <p
            :if={score = @scores[artist.id]}
            id={"score-#{artist.id}"}
            class="text-center text-xs text-muted"
            title="Owned of the Artist's Discogs discography"
          >
            {score.owned} of {score.total} on Discogs<span :if={score[:editions]}>
              · {score.editions.owned} of {score.editions.total} editions</span>
          </p>
        </.link>
      </.cover_grid>

      <.pagination page={@page} total_pages={@total_pages} path={&~p"/artists?#{[page: &1]}"} />
    </Layouts.app>
    """
  end
end
