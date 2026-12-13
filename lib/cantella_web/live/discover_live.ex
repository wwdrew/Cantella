defmodule CantellaWeb.DiscoverLive do
  @moduledoc """
  Discover (#156): music you don't have, from your own library. Artists
  (the first tab) suggests artists you might like, grouped by the artist
  of yours they come from, with those several of yours point to on top.
  New albums lists albums that newly appeared in your artists'
  Discographies, each to Want, mark Not interested, or mark Seen. Gaps
  lists every artist you're missing something by, closest to complete
  first.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.Recall

  alias Cantella.{Authorization, Discover}
  alias Cantella.Acquisition.Wanting
  alias Cantella.Discogs.Checklist
  alias Cantella.Editions
  alias CantellaWeb.DiscogsComponents

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  # Refreshes can change the lists many times a second; reload at most this often.
  @reload_ms 1_000

  # How many "Because you have…" artists show at first, and per "Show more".
  @groups 10
  # How many artists New and Gaps draw at first, and per "Show more".
  @artists_batch 20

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
       tab: :artists,
       expanded: MapSet.new(),
       groups_shown: @groups,
       new_shown: @artists_batch,
       gaps_shown: @artists_batch,
       reload?: false
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab =
      case params["tab"] do
        "gaps" -> :gaps
        "new" -> :new
        _ -> :artists
      end

    show =
      case params["show"] do
        "relationships" -> :relationships
        "similar" -> :similar
        _ -> :all
      end

    {:noreply,
     socket
     |> assign(
       tab: tab,
       show: show,
       gaps: nil,
       related: nil,
       groups_shown: @groups,
       gaps_shown: @artists_batch
     )
     |> load(&recall/4)}
  end

  # `fill` is `recall/4` as a page opens and `recompute/4` after a change.
  defp load(socket, fill \\ &recompute/4) do
    scope = socket.assigns.current_scope
    id = scope.user.id

    socket = fill.(socket, :new, {:discover_new, id}, fn -> ok!(Discover.new(scope)) end)

    case socket.assigns.tab do
      :gaps ->
        load_gaps(socket, scope)

      :artists ->
        show = socket.assigns.show

        fill.(socket, :related, {:related, id, show}, fn ->
          ok!(Discover.related_groups(scope, show))
        end)

      :new ->
        socket
    end
  end

  # Slow enough that the page never waits for it.
  defp load_gaps(socket, scope) do
    key = {:gaps, scope.user.id}

    socket =
      case Cantella.Recent.get(key) do
        {:ok, gaps} -> assign(socket, :gaps, gaps)
        :none -> socket
      end

    if connected?(socket),
      do:
        start_async(socket, :gaps, fn ->
          Cantella.Recent.run(key, fn -> ok!(Discover.gaps(scope)) end)
        end),
      else: socket
  end

  defp ok!({:ok, found}), do: found

  @impl true
  def handle_async(:gaps, {:ok, gaps}, socket), do: {:noreply, assign(socket, :gaps, gaps)}

  def handle_async({:recall, name}, {:ok, value}, socket),
    do: {:noreply, assign(socket, name, value)}

  def handle_async(_name, _failed, socket), do: {:noreply, socket}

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
  def handle_event("more-new", _params, socket),
    do: {:noreply, update(socket, :new_shown, &(&1 + @artists_batch))}

  def handle_event("more-gaps", _params, socket),
    do: {:noreply, update(socket, :gaps_shown, &(&1 + @artists_batch))}

  def handle_event("more-groups", _params, socket),
    do: {:noreply, update(socket, :groups_shown, &(&1 + @groups))}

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

  def handle_event("toggle-group", %{"id" => id}, socket) do
    expanded = socket.assigns.expanded

    expanded =
      if MapSet.member?(expanded, id),
        do: MapSet.delete(expanded, id),
        else: MapSet.put(expanded, id)

    {:noreply, assign(socket, :expanded, expanded)}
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
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Discover" icon="hero-sparkles">
        Discover
        <:subtitle>Music you don't have yet, found from the music you do.</:subtitle>
        <:actions>
          <button
            :if={@can_edit and @tab == :new and @new not in [nil, []]}
            id="see-all"
            phx-click="see-all"
            data-confirm="Mark everything in New as seen?"
            class="btn btn-sm"
          >
            Mark all seen
          </button>
        </:actions>
      </.header>

      <.tabs>
        <:tab id="tab-artists" patch={~p"/discover"} active={@tab == :artists}>Artists</:tab>
        <:tab
          id="tab-new"
          patch={~p"/discover?tab=new"}
          active={@tab == :new}
          count={@new && Enum.sum_by(@new, &length(&1.entries))}
        >
          New albums
        </:tab>
        <:tab id="tab-gaps" patch={~p"/discover?tab=gaps"} active={@tab == :gaps}>Gaps</:tab>
      </.tabs>

      <p
        :if={(@tab == :new and !@new) or (@tab == :artists and !@related)}
        id="discover-loading"
        class="text-sm text-muted"
      >
        Looking through your artists…
      </p>

      <.gaps :if={@tab == :gaps} gaps={@gaps} shown={@gaps_shown} can_edit={@can_edit} />
      <.related
        :if={@tab == :artists and @related}
        groups_shown={@groups_shown}
        related={@related}
        show={@show}
        expanded={@expanded}
        can_edit={@can_edit}
      />

      <.empty :if={@tab == :new and @new == []} id="new-empty">
        Nothing new.
      </.empty>

      <div :if={@tab == :new and @new not in [nil, []]} id="new" class="space-y-4">
        <section
          :for={%{artist: artist, entries: entries} <- Enum.take(@new, @new_shown)}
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
        <button
          :if={length(@new) > @new_shown}
          id="new-more"
          phx-click="more-new"
          class="btn btn-block"
        >
          Show more artists ({length(@new) - @new_shown} left)
        </button>
      </div>
    </Layouts.app>
    """
  end

  attr :gaps, :list, required: true
  attr :shown, :integer, required: true
  attr :can_edit, :boolean, required: true

  defp gaps(assigns) do
    ~H"""
    <p :if={@gaps == nil} id="gaps-loading" class="text-sm text-muted">
      Working through every artist's Discography…
    </p>
    <.empty :if={@gaps == []} id="gaps-empty">
      No gaps.
    </.empty>
    <div :if={@gaps not in [nil, []]} id="gaps" class="space-y-4">
      <section
        :for={%{artist: artist, score: score, entries: entries} <- Enum.take(@gaps, @shown)}
        id={"gaps-artist-#{artist.id}"}
        class="rounded-box border border-base-300"
      >
        <h2 class="flex items-center gap-2 border-b border-base-300 px-4 py-2">
          <.link navigate={~p"/artists/#{artist.id}"} class="font-medium hover:underline">
            {artist.name}
          </.link>
          <span class="gaps-score text-sm text-muted">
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
      <button
        :if={length(@gaps) > @shown}
        id="gaps-more"
        phx-click="more-gaps"
        class="btn btn-block"
      >
        Show more artists ({length(@gaps) - @shown} left)
      </button>
    </div>
    """
  end

  @shown 6

  attr :related, :map, required: true
  attr :groups_shown, :integer, required: true
  attr :show, :atom, required: true
  attr :expanded, :any, required: true
  attr :can_edit, :boolean, required: true

  defp related(assigns) do
    groups = assigns.related.groups

    assigns =
      assign(assigns,
        shown: @shown,
        visible_groups: Enum.take(groups, assigns.groups_shown),
        hidden_groups: max(length(groups) - assigns.groups_shown, 0),
        total: length(assigns.related.shared) + Enum.sum_by(groups, &length(&1.suggestions))
      )

    ~H"""
    <p :if={@total > 0} id="related-summary" class="mb-3 text-sm text-muted">
      {@total} artists you might like, from {length(@related.groups)} of yours. The best
      matches come first.
    </p>
    <div id="related-show" class="join mb-3">
      <.link
        :for={
          {show, label} <- [all: "All", relationships: "Relationships", similar: "Similar artists"]
        }
        id={"related-show-#{show}"}
        patch={
          if show == :all,
            do: ~p"/discover",
            else: ~p"/discover?#{[show: show]}"
        }
        class={["btn btn-sm join-item", @show == show && "btn-active"]}
      >
        {label}
      </.link>
    </div>
    <.empty :if={@related.shared == [] and @related.groups == []} id="related-empty">
      No related artists yet.
    </.empty>
    <div
      :if={@related.shared != [] or @related.groups != []}
      id="related"
      class="space-y-4"
    >
      <section
        :if={@related.shared != []}
        id="related-shared"
        class="rounded-box border border-primary/40"
      >
        <h2 class="border-b border-base-300 px-4 py-2 font-medium">
          Several of your artists point to these
        </h2>
        <.suggestions
          group="shared"
          suggestions={@related.shared}
          expanded={@expanded}
          shown={@shown}
          can_edit={@can_edit}
          because
        />
      </section>

      <section
        :for={%{artist: artist, suggestions: suggestions} <- @visible_groups}
        id={"related-group-#{artist.id}"}
        class="rounded-box border border-base-300"
      >
        <h2 class="border-b border-base-300 px-4 py-2">
          <span class="text-sm text-muted">Because you have</span>
          <.link navigate={~p"/artists/#{artist.id}"} class="font-medium hover:underline">
            {artist.name}
          </.link>
        </h2>
        <.suggestions
          group={artist.id}
          suggestions={suggestions}
          expanded={@expanded}
          shown={@shown}
          can_edit={@can_edit}
        />
      </section>
      <button
        :if={@hidden_groups > 0}
        id="related-more-groups"
        phx-click="more-groups"
        class="btn btn-block"
      >
        Show {min(@hidden_groups, 10)} more of your artists ({@hidden_groups} left)
      </button>
    </div>
    """
  end

  attr :group, :string, required: true
  attr :suggestions, :list, required: true
  attr :expanded, :any, required: true
  attr :shown, :integer, required: true
  attr :can_edit, :boolean, required: true
  attr :because, :boolean, default: false, doc: "name the artists it comes from"

  defp suggestions(assigns) do
    open? = MapSet.member?(assigns.expanded, assigns.group)
    hidden = max(length(assigns.suggestions) - assigns.shown, 0)

    assigns =
      assign(assigns,
        visible:
          if(open?, do: assigns.suggestions, else: Enum.take(assigns.suggestions, assigns.shown)),
        hidden: hidden,
        open?: open?
      )

    ~H"""
    <ul class="row-list">
      <li
        :for={artist <- @visible}
        id={"related-#{Base.url_encode64(artist.key, padding: false)}-#{@group}"}
        class="flex flex-wrap items-center gap-3 px-4 py-2"
      >
        <div class="min-w-0 flex-1">
          <p class="font-medium">{artist.name}</p>
          <p class="related-reasons text-xs text-muted">
            <%= if @because do %>
              {because(artist.reasons)}
            <% else %>
              {Enum.map_join(artist.reasons, " · ", &how/1)}
            <% end %>
          </p>
        </div>
        <div :if={@can_edit} class="flex gap-1">
          <.link
            navigate={~p"/artists/add?#{[name: artist.name]}"}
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
    <button
      :if={@hidden > 0}
      phx-click="toggle-group"
      phx-value-id={@group}
      class="btn btn-ghost btn-sm w-full rounded-t-none"
    >
      {if @open?, do: "Show fewer", else: "Show #{@hidden} more"}
    </button>
    """
  end

  defp because(reasons) do
    names = reasons |> Enum.map(& &1.artist.name) |> Enum.uniq()
    "Because you have #{Enum.join(names, ", ")}"
  end

  # What it is to the artist whose section it's in.
  defp how(%{relation: relation, sources: sources}) do
    text =
      case relation do
        "member" -> "Member of them"
        "member_of" -> "Has them as a member"
        "alias" -> "Another name of theirs"
        "subgroup" -> "Group related to them"
        "collaborator" -> "Collaborated with them"
        "similar" -> "Similar"
      end

    "#{text} (#{Enum.map_join(sources, ", ", &Editions.source_name/1)})"
  end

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
        <p class="text-xs text-muted">
          {[DiscogsComponents.kind_name(@entry.item.kind), @entry.item.year]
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
end
