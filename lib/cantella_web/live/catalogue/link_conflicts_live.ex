defmodule CantellaWeb.Catalogue.LinkConflictsLive do
  @moduledoc """
  Every Artist or Release whose tags name a different Discogs or
  MusicBrainz entry from the one linked, to settle one after another
  without leaving the page. Each leaves the list once settled.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents
  import CantellaWeb.LinkConflictComponents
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
     |> assign(
       source: source,
       source_name: name,
       page_title: "#{name} links to settle",
       confirm_clear?: false
     )
     |> load()
     |> ask_for_details()}
  end

  def mount(_params, _session, socket), do: {:ok, push_navigate(socket, to: ~p"/metadata")}

  # Once connected, ask the source for whatever the rows still lack.
  defp ask_for_details(socket) do
    if connected?(socket),
      do:
        LinkConflicts.request_details(
          socket.assigns.current_scope,
          socket.assigns.source,
          socket.assigns.conflicts
        )

    socket
  end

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

  def handle_event("ask-settle-clear", _params, socket),
    do: {:noreply, assign(socket, :confirm_clear?, true)}

  def handle_event("cancel-settle-clear", _params, socket),
    do: {:noreply, assign(socket, :confirm_clear?, false)}

  # Each clear one gets the choice its own button already highlights.
  def handle_event("settle-clear", _params, socket) do
    {_name, mod} = @sources[socket.assigns.source]
    scope = socket.assigns.current_scope

    results =
      for {c, choice} <- clear_ones(socket.assigns.conflicts) do
        mod.resolve(scope, c.link.id, choice)
      end

    settled = Enum.count(results, &(&1 == :ok))

    {:noreply,
     socket
     |> assign(:confirm_clear?, false)
     |> put_flash(:info, "Settled #{settled}. The rest are yours to look at.")
     |> load()}
  end

  @impl true
  def handle_info({source, :changed}, socket) when source in [:discogs, :musicbrainz],
    do: {:noreply, load(socket)}

  defp subject_path(%{type: "artist", id: id}), do: ~p"/artists/#{id}"
  defp subject_path(%{type: "release", id: id}), do: ~p"/releases/#{id}"

  attr :c, :map, required: true

  defp use_button(assigns) do
    ~H"""
    <button
      id={"conflict-#{@c.link.id}-use"}
      phx-click="resolve"
      phx-value-id={@c.link.id}
      phx-value-choice="use"
      class={["btn btn-sm", favours(@c) != :current && "btn-primary"]}
    >
      Use {if @c.link.origin == :disc_id, do: "the rip log's", else: "the tags'"} {@c.type}: “{@c.link.name ||
        @c.link.external_id}”
    </button>
    """
  end

  attr :c, :map, required: true

  defp keep_button(assigns) do
    ~H"""
    <button
      :if={@c.current}
      id={"conflict-#{@c.link.id}-keep"}
      phx-click="resolve"
      phx-value-id={@c.link.id}
      phx-value-choice="keep"
      class={["btn btn-sm", favours(@c) == :current && "btn-primary"]}
    >
      Keep the link: “{@c.current.name || @c.current.external_id}”
    </button>
    """
  end

  # Rows Cantella is sure about, with the choice it favours.
  defp clear_ones(conflicts) do
    for %{compare: %{verdict: %{kind: :clear, favours: favours}}} = c <- conflicts,
        favours in [:tags, :current],
        do: {c, if(favours == :tags, do: :use, else: :keep)}
  end

  defp clear_line({c, :use}),
    do: "#{c.name}: use “#{c.link.name || c.link.external_id}”"

  defp clear_line({c, :keep}),
    do:
      "#{c.name}: keep “#{(c.current && (c.current.name || c.current.external_id)) || "the link"}”"

  defp favours(%{compare: %{verdict: %{favours: favours}}}), do: favours
  defp favours(_row), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={String.to_existing_atom(@source)} />
      <.header eyebrow="Manage" icon="hero-link">{@page_title}</.header>

      <.help_panel
        id="conflicts-help"
        steps={[
          "Each box shows your album's details beside the two releases in dispute, with a tick where they agree and a cross where they don't.",
          "Cantella says which one fits your files better, and highlights that button.",
          "Open \"Compare the tracks one by one\" if you want to check the track lists. Then press a button."
        ]}
      >
        Your tags (or a rip log) and Cantella's link disagree about which {@source_name} release an
        album is. Nothing changes until you press a button, and none of your files are touched.
      </.help_panel>

      <p :if={@conflicts == []} id="conflicts-empty" class="text-sm text-muted">
        All done: nothing is waiting for you here.
        <.link navigate={~p"/metadata"} class="link">Back to Metadata</.link>
      </p>

      <section
        :if={length(clear_ones(@conflicts)) >= 2}
        id="settle-clear"
        class="panel space-y-2"
      >
        <p class="font-medium">
          Cantella is sure about {length(clear_ones(@conflicts))} of these.
        </p>
        <ul class="list-disc pl-5 text-sm text-muted">
          <li :for={one <- clear_ones(@conflicts)}>{clear_line(one)}</li>
        </ul>
        <button
          :if={!@confirm_clear?}
          id="settle-clear-ask"
          type="button"
          phx-click="ask-settle-clear"
          class="btn btn-sm btn-primary"
        >
          Settle these {length(clear_ones(@conflicts))} the way Cantella suggests
        </button>
        <div :if={@confirm_clear?} id="settle-clear-confirm" class="flex flex-wrap items-center gap-2">
          <span class="text-sm">
            Settle all {length(clear_ones(@conflicts))} as listed? Your files aren't changed, and
            each rejected link stays turned down.
          </span>
          <button
            id="settle-clear-yes"
            type="button"
            phx-click="settle-clear"
            class="btn btn-sm btn-primary"
          >
            Yes, settle them
          </button>
          <button
            id="settle-clear-no"
            type="button"
            phx-click="cancel-settle-clear"
            class="btn btn-sm"
          >
            Cancel
          </button>
        </div>
      </section>

      <ul id="conflicts" class="space-y-2">
        <li :for={c <- @conflicts} id={"conflict-#{c.link.id}"} class="panel space-y-3">
          <p>
            <.link navigate={subject_path(c)} class="link font-medium">{c.name}</.link>
            <span :if={c.artist_name} class="text-sm text-muted">by {c.artist_name}</span>
          </p>

          <.conflict_detail
            id={"conflict-#{c.link.id}-detail"}
            source={@source}
            row={c}
          >
            <:use_action><.use_button c={c} /></:use_action>
            <:keep_action><.keep_button c={c} /></:keep_action>
          </.conflict_detail>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
