defmodule CantellaWeb.Catalogue.SuggestedValuesLive do
  @moduledoc """
  Every Release with Suggested values waiting, and every pair of Releases
  a source lists as one album, to work through on one page.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents

  import CantellaWeb.SuggestionComponents

  alias Cantella.{Discogs, MusicBrainz, Suggestions}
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

    {:ok, socket |> assign(:page_title, "Suggested values") |> load()}
  end

  defp load(socket) do
    {:ok, waiting} = Suggestions.waiting(socket.assigns.current_scope)
    assign(socket, waiting: waiting, grouping: Suggestions.grouping())
  end

  @impl true
  def handle_event("suggestions-" <> _ = event, params, socket) do
    case handle_suggestion_event(event, params, socket.assigns.current_scope) do
      {:navigate, path} -> {:noreply, push_navigate(socket, to: path)}
      {kind, message} -> {:noreply, socket |> put_flash(kind, message) |> load()}
    end
  end

  @impl true
  def handle_info({:discogs, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:musicbrainz, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:acoustid, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info({:release_groups, :changed}, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:suggestions} />
      <.header>
        Suggested values
        <:hint>
          What Discogs and MusicBrainz know that your files don't, or say differently. Nothing is written until
          you've checked a preview, and your values stand until then.
        </:hint>
      </.header>

      <.empty :if={@waiting == [] and @grouping == []} id="suggested-values-empty">
        Nothing to suggest. <.link navigate={~p"/releases"} class="link">Back to Releases</.link>
      </.empty>

      <div :if={@grouping != []} id="grouping-suggestions" class="space-y-2">
        <.grouping_suggestion
          :for={pair <- @grouping}
          id={"grouping-suggestion-#{elem(pair.releases, 0).id}-#{elem(pair.releases, 1).id}"}
          pair={pair}
        />
      </div>

      <div id="suggested-values" class="space-y-4">
        <.suggested_values
          :for={row <- @waiting}
          id={"suggested-#{row.release.id}"}
          release={row.release}
          suggestions={row.suggestions}
          tracks={row.tracks}
          title={false}
        />
      </div>
    </Layouts.app>
    """
  end
end
