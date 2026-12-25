defmodule CantellaWeb.Catalogue.EditionsLive do
  @moduledoc """
  Every Release whose edition in one source (Discogs or MusicBrainz)
  waits for an Editor, to choose one after another without leaving the
  page. Each disappears once chosen. Grouped by Artist, then Release, each
  folding open and shut with a summary in its header; Artists start folded.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents

  import CantellaWeb.EditionComponents
  import CantellaWeb.WorklistComponents

  alias Cantella.{Discogs, Editions, MusicBrainz}

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(_params, _session, socket) do
    source = to_string(socket.assigns.live_action)

    if connected?(socket) do
      Discogs.subscribe()
      MusicBrainz.subscribe()
    end

    {:ok,
     socket
     |> assign(:source, source)
     |> assign(:confirm_sure?, false)
     |> assign(:page_title, "Find your releases on #{Editions.source_name(source)}")
     |> init()
     |> load()}
  end

  defp load(socket) do
    {:ok, waiting} = Editions.waiting(socket.assigns.current_scope, socket.assigns.source)
    assign(socket, :waiting, waiting)
  end

  @impl true
  def handle_event("look-again-all", _params, socket) do
    count = Editions.look_again_all([socket.assigns.source])

    {:noreply,
     put_flash(
       socket,
       :info,
       "Looking again at #{count} releases in the background. Ones whose album is found leave this list by themselves."
     )}
  end

  def handle_event("ask-link-sure", _params, socket),
    do: {:noreply, assign(socket, :confirm_sure?, true)}

  def handle_event("cancel-link-sure", _params, socket),
    do: {:noreply, assign(socket, :confirm_sure?, false)}

  # Each release with one clear match is linked to it, as if its button was pressed.
  def handle_event("link-sure", _params, socket) do
    scope = socket.assigns.current_scope

    linked =
      for {_row, candidate} <- sure_ones(socket.assigns.waiting),
          match?({:ok, _}, Editions.choose(scope, candidate.id)),
          do: candidate.id

    {:noreply,
     socket
     |> assign(:confirm_sure?, false)
     |> put_flash(:info, "Linked #{length(linked)}. The rest are yours to look at.")
     |> load()}
  end

  def handle_event("edition-" <> _ = event, params, socket) do
    {kind, message} = EventHandlers.Edition.handle(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load()}
  end

  @impl true
  def handle_info({source, :changed}, socket) when source in [:discogs, :musicbrainz],
    do: {:noreply, load(socket)}

  # Releases with exactly one candidate that's a sure match and no other
  # that's even possible, each with that candidate.
  defp sure_ones(waiting) do
    for %{search: %{searched_at: %DateTime{}, dismissed_at: nil, candidates: candidates}} = row <-
          waiting,
        scored =
          for(
            c <- candidates,
            is_nil(c.rejection),
            score = Editions.score(c),
            score != nil,
            do: {score, c}
          ),
        [{best, candidate} | rest] <- [Enum.sort_by(scored, &elem(&1, 0), :desc)],
        Editions.match_level(best) == :likely,
        Enum.all?(rest, fn {score, _} -> Editions.match_level(score) == :unlikely end),
        do: {row, candidate}
  end

  defp likely?(%{search: search}) do
    case best_score(search) do
      nil -> false
      score -> Editions.match_level(score) == :likely
    end
  end

  defp searching?(%{search: search}), do: search && is_nil(search.searched_at)

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :artists, by_artist(assigns.waiting))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={String.to_existing_atom(@source)} />
      <.header eyebrow="Manage" icon="hero-tag">{@page_title}</.header>

      <.help_panel
        id={"#{@source}-help"}
        steps={[
          "Press the button below first. Cantella works out the album itself, and releases it manages leave this list.",
          "You never have to pick one. Cantella doesn't guess, so a release stays here only until you pick, or skip it.",
          "Pick an entry only if you know which edition (pressing) is yours. If none is, press \"None of these are right\"."
        ]}
      >
        This list is only for the exact edition (the pressing), which Cantella can't always tell. The
        album is what matters most, and Cantella finds that from {Editions.source_name(@source)} and from
        your audio without being asked. Nothing changes until you press a button.
      </.help_panel>

      <div
        :if={@waiting != []}
        id={"#{@source}-look-again"}
        class="panel flex flex-wrap items-center gap-3"
      >
        <button
          id={"#{@source}-look-again-all"}
          phx-click="look-again-all"
          class="btn btn-primary btn-sm"
        >
          Let Cantella look for the albums again
        </button>
        <span class="text-sm text-muted">
          Searches the {length(@waiting)} releases below again, in the background. It links the
          album where it can tell, and takes the track list and year from it.
        </span>
      </div>

      <section
        :if={length(sure_ones(@waiting)) >= 2}
        id={"#{@source}-link-sure"}
        class="panel space-y-2"
      >
        <p class="font-medium">
          {length(sure_ones(@waiting))} of these have one clear match and nothing else close.
        </p>
        <ul class="list-disc pl-5 text-sm text-muted">
          <li :for={{row, c} <- sure_ones(@waiting)}>
            {row.release.title}: “{c.title}”{if c.year, do: " (#{c.year})"}
          </li>
        </ul>
        <button
          :if={!@confirm_sure?}
          id={"#{@source}-link-sure-ask"}
          type="button"
          phx-click="ask-link-sure"
          class="btn btn-sm btn-primary"
        >
          Link these {length(sure_ones(@waiting))} to their match
        </button>
        <div
          :if={@confirm_sure?}
          id={"#{@source}-link-sure-confirm"}
          class="flex flex-wrap items-center gap-2"
        >
          <span class="text-sm">
            Link all {length(sure_ones(@waiting))} as listed? Your files aren't changed, and
            you can unlink any of them afterwards.
          </span>
          <button
            id={"#{@source}-link-sure-yes"}
            type="button"
            phx-click="link-sure"
            class="btn btn-sm btn-primary"
          >
            Yes, link them
          </button>
          <button
            id={"#{@source}-link-sure-no"}
            type="button"
            phx-click="cancel-link-sure"
            class="btn btn-sm"
          >
            Cancel
          </button>
        </div>
      </section>

      <p :if={@waiting == []} id={"#{@source}-editions-empty"} class="text-sm text-muted">
        All done: nothing is waiting for you here.
        <.link navigate={~p"/releases"} class="link">Back to Releases</.link>
      </p>

      <div id={"#{@source}-editions"} class="space-y-2">
        <.artist_fold
          :for={artist <- @artists}
          id={"#{@source}-artist-#{artist.key}"}
          group={artist}
          open={@open}
        >
          <:summary :let={group}>
            {ngettext("1 release to check", "%{count} releases to check", length(group.rows))}
            <span :if={count(group, &likely?/1) > 0}>
              · {ngettext(
                "1 looks like a sure match",
                "%{count} look like sure matches",
                count(group, &likely?/1)
              )}
            </span>
            <span :if={count(group, &searching?/1) > 0}>
              · {count(group, &searching?/1)} still searching
            </span>
          </:summary>
          <.item_fold
            :for={row <- artist.rows}
            id={"#{@source}-release-#{row.release.id}"}
            key={row.release.id}
            folded={@folded}
          >
            <:header>
              <span class="font-medium">{row.release.title}</span>
              <span class="text-xs text-muted">
                {CantellaWeb.CatalogueComponents.edition_line(row.release)}
              </span>
              <span class="ml-auto text-xs text-muted">{release_status(row.search)}</span>
            </:header>
            <.edition_picker
              id={"#{@source}-edition-#{row.release.id}"}
              source={@source}
              release={row.release}
              search={row.search}
              title={false}
              heading={false}
            />
          </.item_fold>
        </.artist_fold>
      </div>
    </Layouts.app>
    """
  end

  defp release_status(%{searched_at: nil}), do: "Looking…"

  defp release_status(search) do
    case best_score(search) do
      nil -> "Nothing found"
      score -> "Best match #{score}%"
    end
  end
end
