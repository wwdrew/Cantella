defmodule CantellaWeb.Catalogue.LinkConflictsLive do
  @moduledoc """
  Every Artist or Release whose tags name a different Discogs or
  MusicBrainz entry from the one linked, to settle one after another
  without leaving the page. Each leaves the list once settled.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents
  import CantellaWeb.WorklistComponents

  alias Cantella.{Discogs, LinkConflicts, MusicBrainz}

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @sources %{"discogs" => {"Discogs", Discogs}, "musicbrainz" => {"MusicBrainz", MusicBrainz}}

  @impl true
  def mount(%{"source" => source}, _session, socket) when is_map_key(@sources, source) do
    if connected?(socket) do
      Discogs.subscribe()
      MusicBrainz.subscribe()
    end

    {name, _mod} = @sources[source]

    {:ok,
     socket
     |> assign(source: source, source_name: name, page_title: "#{name} links to settle")
     |> load()}
  end

  def mount(_params, _session, socket), do: {:ok, push_navigate(socket, to: ~p"/metadata")}

  defp load(socket) do
    assign(
      socket,
      :conflicts,
      LinkConflicts.list(socket.assigns.current_scope, socket.assigns.source)
    )
  end

  @impl true
  def handle_event("resolve", %{"id" => id, "choice" => choice}, socket)
      when choice in ["use", "keep"] do
    {_name, mod} = @sources[socket.assigns.source]

    case mod.resolve(socket.assigns.current_scope, id, String.to_existing_atom(choice)) do
      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Only Editors can fix this.")}

      {:error, _} ->
        {:noreply, socket |> put_flash(:error, "That didn't work.") |> load()}

      _ ->
        {:noreply, socket |> put_flash(:info, "Settled.") |> load()}
    end
  end

  @impl true
  def handle_info({source, :changed}, socket) when source in [:discogs, :musicbrainz],
    do: {:noreply, load(socket)}

  defp subject_path(%{type: "artist", id: id}), do: ~p"/artists/#{id}"
  defp subject_path(%{type: "release", id: id}), do: ~p"/releases/#{id}"

  defp link_url(source, link),
    do: if(source == "discogs", do: Discogs.url(link), else: MusicBrainz.url(link))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={String.to_existing_atom(@source)} />
      <.header eyebrow="Manage" icon="hero-link">{@page_title}</.header>

      <.help_panel
        id="conflicts-help"
        steps={[
          "Each row below has tags that name one #{@source_name} entry while a different one is linked.",
          "Press \"Use what the tags say\" if the tags are right, or \"Keep the link\" if the link is.",
          "Click the album's name to open it first if you want to check."
        ]}
      >
        Your tags and Cantella's link can disagree about which {@source_name} entry an album or
        artist is. Nothing changes until you press a button, and none of your files are touched.
      </.help_panel>

      <p :if={@conflicts == []} id="conflicts-empty" class="text-sm text-muted">
        All done: nothing is waiting for you here.
        <.link navigate={~p"/metadata"} class="link">Back to Metadata</.link>
      </p>

      <ul id="conflicts" class="space-y-2">
        <li :for={c <- @conflicts} id={"conflict-#{c.link.id}"} class="panel space-y-2">
          <p>
            <.link navigate={subject_path(c)} class="link font-medium">{c.name}</.link>
            <span :if={c.artist_name} class="text-sm text-muted">by {c.artist_name}</span>
          </p>
          <p class="text-sm">
            {if c.link.origin == :disc_id, do: "The disc in your rip log is", else: "Your tags say"}
            <a href={link_url(@source, c.link)} target="_blank" rel="noopener" class="link">
              {c.link.name || c.link.external_id}
            </a>
            <span :if={c.current}>
              but it's linked to
              <a href={link_url(@source, c.current)} target="_blank" rel="noopener" class="link">
                {c.current.name || c.current.external_id}
              </a>
            </span>
          </p>
          <div class="flex flex-wrap gap-2">
            <button
              id={"conflict-#{c.link.id}-use"}
              phx-click="resolve"
              phx-value-id={c.link.id}
              phx-value-choice="use"
              class="btn btn-primary btn-sm"
            >
              {if c.link.origin == :disc_id,
                do: "Use what the rip log says",
                else: "Use what the tags say"}
            </button>
            <button
              :if={c.current}
              id={"conflict-#{c.link.id}-keep"}
              phx-click="resolve"
              phx-value-id={c.link.id}
              phx-value-choice="keep"
              class="btn btn-sm"
            >
              Keep the link
            </button>
          </div>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
