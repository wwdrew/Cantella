defmodule CantellaWeb.DiscoverLive do
  @moduledoc """
  Discover (#156): music you don't have, from your own library. New lists
  albums that newly appeared in your artists' Discographies, each to Want,
  mark Not interested, or mark Seen. Gaps lists every artist you're
  missing something by, closest to complete first. Related lists artists
  not in the library that the sources relate to yours.
  """
  use CantellaWeb, :live_view

  alias Cantella.{Authorization, Discover}
  alias Cantella.Acquisition.Wanting
  alias Cantella.Discogs.Checklist

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  # Refreshes can change the lists many times a second; reload at most this often.
  @reload_ms 1_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Discover.subscribe()
      Cantella.Discogs.subscribe()
      Cantella.MusicBrainz.subscribe()
      Cantella.Acquisition.subscribe()
      Cantella.ListenBrainz.subscribe()
    end

    {:ok,
     assign(socket,
       page_title: "Discover",
       can_edit: Authorization.can?(socket.assigns.current_scope, :edit_library),
       tab: :new,
       reload?: false
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab =
      case params["tab"] do
        "gaps" -> :gaps
        "related" -> :related
        _ -> :new
      end

    show =
      case params["show"] do
        "relationships" -> :relationships
        "similar" -> :similar
        _ -> :all
      end

    {:noreply, socket |> assign(tab: tab, show: show, gaps: nil, related: nil) |> load()}
  end

  defp load(socket) do
    {:ok, new} = Discover.new(socket.assigns.current_scope)
    socket = assign(socket, new: new, new_count: Enum.sum_by(new, &length(&1.entries)))

    scope = socket.assigns.current_scope

    case socket.assigns.tab do
      :gaps ->
        start_async(socket, :gaps, fn -> Discover.gaps(scope) end)

      :related ->
        {:ok, related} = Discover.related(scope, socket.assigns.show)
        assign(socket, :related, related)

      :new ->
        socket
    end
  end

  @impl true
  def handle_async(:gaps, {:ok, {:ok, gaps}}, socket), do: {:noreply, assign(socket, :gaps, gaps)}
  def handle_async(:gaps, _failed, socket), do: {:noreply, socket}

  @impl true
  def handle_info(:reload, socket), do: {:noreply, socket |> assign(:reload?, false) |> load()}

  def handle_info({_source, :changed}, %{assigns: %{reload?: true}} = socket),
    do: {:noreply, socket}

  def handle_info({_source, :changed}, socket) do
    Process.send_after(self(), :reload, @reload_ms)
    {:noreply, assign(socket, :reload?, true)}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("want", %{"artist" => artist_id, "key" => key}, socket) do
    entry = find(socket, artist_id, key)
    item = entry.item

    {:ok, wanted} =
      Wanting.want(socket.assigns.current_scope, %{
        artist_id: artist_id,
        source: if(item.item_type == "release-group", do: "musicbrainz", else: "discogs"),
        item_type: item.item_type,
        item_id: item.discogs_id,
        title: item.title,
        year: item.year
      })

    {:noreply, socket |> put_flash(:info, "Wanted: searching for #{wanted.title}.") |> load()}
  end

  def handle_event("not-interested", %{"artist" => artist_id, "key" => key}, socket) do
    entry = find(socket, artist_id, key)

    :ok =
      Checklist.not_interested(
        socket.assigns.current_scope,
        {entry.item.item_type, entry.item.discogs_id},
        true
      )

    {:noreply, load(socket)}
  end

  def handle_event("seen", %{"artist" => artist_id, "key" => key}, socket) do
    :ok = Discover.see(socket.assigns.current_scope, find(socket, artist_id, key).keys)
    {:noreply, load(socket)}
  end

  def handle_event("dismiss-artist", %{"name" => name}, socket) do
    :ok = Discover.dismiss_artist(socket.assigns.current_scope, name)
    {:noreply, socket |> put_flash(:info, "#{name} won't be suggested again.") |> load()}
  end

  def handle_event("see-all", _params, socket) do
    :ok = Discover.see_all(socket.assigns.current_scope)
    {:noreply, socket |> put_flash(:info, "Marked everything in New as seen.") |> load()}
  end

  defp find(socket, artist_id, key) do
    (socket.assigns.new ++ (socket.assigns.gaps || []))
    |> Enum.filter(&(&1.artist.id == artist_id))
    |> Enum.flat_map(& &1.entries)
    |> Enum.find(&(key(&1) == key))
  end

  defp key(entry), do: "#{entry.item.item_type}-#{entry.item.discogs_id}"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Discover
        <:subtitle>Music you don't have yet, found from the music you do.</:subtitle>
        <:actions>
          <button
            :if={@can_edit and @tab == :new and @new != []}
            id="see-all"
            phx-click="see-all"
            data-confirm="Mark everything in New as seen?"
            class="btn btn-sm"
          >
            Mark all seen
          </button>
        </:actions>
      </.header>

      <div role="tablist" class="tabs tabs-border mb-4">
        <.link
          id="tab-new"
          role="tab"
          patch={~p"/discover"}
          class={["tab gap-2", @tab == :new && "tab-active"]}
        >
          New <span :if={@new_count > 0} class="badge badge-sm badge-primary">{@new_count}</span>
        </.link>
        <.link
          id="tab-gaps"
          role="tab"
          patch={~p"/discover?tab=gaps"}
          class={["tab", @tab == :gaps && "tab-active"]}
        >
          Gaps
        </.link>
        <.link
          id="tab-related"
          role="tab"
          patch={~p"/discover?tab=related"}
          class={["tab", @tab == :related && "tab-active"]}
        >
          Related
        </.link>
      </div>

      <.gaps :if={@tab == :gaps} gaps={@gaps} can_edit={@can_edit} />
      <.related :if={@tab == :related} related={@related} show={@show} can_edit={@can_edit} />

      <p :if={@tab == :new and @new == []} id="new-empty" class="text-sm text-base-content/60">
        Nothing new. When a refresh finds an album your artists' Discogs or MusicBrainz lists
        didn't have before, it's listed here.
      </p>

      <div :if={@tab == :new and @new != []} id="new" class="space-y-4">
        <section
          :for={%{artist: artist, entries: entries} <- @new}
          id={"new-artist-#{artist.id}"}
          class="rounded-box border border-base-300"
        >
          <h2 class="border-b border-base-300 px-4 py-2 font-medium">
            <.link navigate={~p"/artists/#{artist.id}"} class="hover:underline">
              {artist.name}
            </.link>
          </h2>
          <ul class="divide-y divide-base-300">
            <.album
              :for={entry <- entries}
              id={"new-#{key(entry)}"}
              artist={artist}
              entry={entry}
              can_edit={@can_edit}
              seen
            >
              <:about>appeared {CantellaWeb.Format.datetime(entry.appeared_at)}</:about>
            </.album>
          </ul>
        </section>
      </div>
    </Layouts.app>
    """
  end

  attr :gaps, :list, required: true
  attr :can_edit, :boolean, required: true

  defp gaps(assigns) do
    ~H"""
    <p :if={@gaps == nil} id="gaps-loading" class="text-sm text-base-content/60">
      Working through every artist's Discography…
    </p>
    <p :if={@gaps == []} id="gaps-empty" class="text-sm text-base-content/60">
      No gaps: you hold everything your artists' Discographies list, or have marked it
      Not interested.
    </p>
    <div :if={@gaps not in [nil, []]} id="gaps" class="space-y-4">
      <section
        :for={%{artist: artist, score: score, entries: entries} <- @gaps}
        id={"gaps-artist-#{artist.id}"}
        class="rounded-box border border-base-300"
      >
        <h2 class="flex items-center gap-2 border-b border-base-300 px-4 py-2">
          <.link navigate={~p"/artists/#{artist.id}"} class="font-medium hover:underline">
            {artist.name}
          </.link>
          <span class="gaps-score text-sm text-base-content/60">
            {score.owned} of {score.total}
          </span>
        </h2>
        <ul class="divide-y divide-base-300">
          <.album
            :for={entry <- entries}
            id={"gap-#{key(entry)}"}
            artist={artist}
            entry={entry}
            can_edit={@can_edit}
          />
        </ul>
      </section>
    </div>
    """
  end

  attr :related, :list, required: true
  attr :show, :atom, required: true
  attr :can_edit, :boolean, required: true

  defp related(assigns) do
    ~H"""
    <div id="related-show" class="join mb-3">
      <.link
        :for={
          {show, label} <- [all: "All", relationships: "Relationships", similar: "Similar artists"]
        }
        id={"related-show-#{show}"}
        patch={
          if show == :all,
            do: ~p"/discover?tab=related",
            else: ~p"/discover?#{[tab: "related", show: show]}"
        }
        class={["btn btn-sm join-item", @show == show && "btn-active"]}
      >
        {label}
      </.link>
    </div>
    <p :if={@related == []} id="related-empty" class="text-sm text-base-content/60">
      No related artists yet. They're found as each artist's Discography is refreshed: band
      members, the groups they're in, aliases and collaborators from Discogs and MusicBrainz,
      and similar artists from ListenBrainz, Last.fm, Deezer, TIDAL and Apple Music.
    </p>
    <ul
      :if={@related not in [nil, []]}
      id="related"
      class="divide-y divide-base-300 rounded-box border border-base-300"
    >
      <li
        :for={artist <- @related}
        id={"related-#{Base.url_encode64(artist.key, padding: false)}"}
        class="flex flex-wrap items-center gap-3 px-4 py-2"
      >
        <div class="min-w-0 flex-1">
          <p class="font-medium">{artist.name}</p>
          <p class="related-reasons text-xs text-base-content/60">
            {Enum.map_join(artist.reasons, " · ", &reason/1)}
          </p>
        </div>
        <div :if={@can_edit} class="flex gap-1">
          <.link
            navigate={~p"/wanted/add?#{[name: artist.name]}"}
            class="btn btn-xs btn-primary"
          >
            Want
          </.link>
          <button
            phx-click="dismiss-artist"
            phx-value-name={artist.name}
            class="btn btn-xs btn-ghost"
          >
            Not interested
          </button>
        </div>
      </li>
    </ul>
    """
  end

  defp reason(%{relation: relation, artist: artist, sources: sources}) do
    name = artist.name

    text =
      case relation do
        "member" -> "Member of #{name}"
        "member_of" -> "Has #{name} as a member"
        "alias" -> "Another name of #{name}"
        "subgroup" -> "Group related to #{name}"
        "collaborator" -> "Collaborated with #{name}"
        "similar" -> "Similar to #{name}"
      end

    "#{text} (#{Enum.map_join(sources, ", ", &source_name/1)})"
  end

  defp source_name("discogs"), do: "Discogs"
  defp source_name("musicbrainz"), do: "MusicBrainz"
  defp source_name("listenbrainz"), do: "ListenBrainz"
  defp source_name("lastfm"), do: "Last.fm"
  defp source_name("deezer"), do: "Deezer"
  defp source_name("tidal"), do: "TIDAL"
  defp source_name("apple_music"), do: "Apple Music"

  attr :id, :string, required: true
  attr :artist, :map, required: true
  attr :entry, :map, required: true
  attr :can_edit, :boolean, required: true
  attr :seen, :boolean, default: false, doc: "offer Seen, as New does"
  slot :about

  defp album(assigns) do
    ~H"""
    <li id={@id} class="flex flex-wrap items-center gap-3 px-4 py-2">
      <img
        :if={@entry.item.thumb}
        src={@entry.item.thumb}
        alt=""
        class="size-10 rounded object-cover"
      />
      <div :if={!@entry.item.thumb} class="grid size-10 place-items-center rounded bg-base-200">
        <.icon name="hero-musical-note" class="size-5 text-base-content/40" />
      </div>
      <div class="min-w-0 flex-1">
        <p class="font-medium">{@entry.item.title}</p>
        <p class="text-xs text-base-content/60">
          {[kind_name(@entry.item.kind), @entry.item.year]
          |> Enum.filter(& &1)
          |> Enum.join(" · ")}
          <span :for={about <- @about}>· {render_slot(about)}</span>
        </p>
      </div>
      <span :if={Map.get(@entry, :wanted)} class="badge badge-sm badge-ghost">Wanted</span>
      <div :if={@can_edit and !Map.get(@entry, :wanted)} class="flex gap-1">
        <button
          phx-click="want"
          phx-value-artist={@artist.id}
          phx-value-key={key(@entry)}
          class="btn btn-xs btn-primary"
        >
          Want
        </button>
        <button
          phx-click="not-interested"
          phx-value-artist={@artist.id}
          phx-value-key={key(@entry)}
          class="btn btn-xs btn-ghost"
        >
          Not interested
        </button>
        <button
          :if={@seen}
          phx-click="seen"
          phx-value-artist={@artist.id}
          phx-value-key={key(@entry)}
          class="btn btn-xs btn-ghost"
        >
          Seen
        </button>
      </div>
    </li>
    """
  end

  defp kind_name(:album), do: "Album"
  defp kind_name(:ep), do: "EP"
  defp kind_name(:single), do: "Single"
  defp kind_name(:live), do: "Live"
  defp kind_name(:compilation), do: "Compilation"
  defp kind_name(:other), do: "Other"
  defp kind_name(nil), do: nil
end
