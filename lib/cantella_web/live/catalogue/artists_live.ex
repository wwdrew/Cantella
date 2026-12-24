defmodule CantellaWeb.Catalogue.ArtistsLive do
  @moduledoc """
  Artists (#169), as BookOrbit lays out its authors: round portraits from
  each artist's photo, or their latest cover, or their initials on a colour of their own,
  ringed by how many of their studio albums you hold. Letter by letter
  with an A–Z rail, a toolbar to search, sort and narrow, and more loading
  as you scroll.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents

  alias Cantella.{Catalogue, Discover}

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  # How many more load each time the end comes into view.
  @step 60

  @sorts [name: "Name", albums: "Most albums", added: "Recently added"]
  @filters [recent: "Added this week", unlinked: "Not linked"]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Cantella.Library.subscribe_scans()
      Cantella.Catalogue.Grouping.subscribe()
      Cantella.Activity.subscribe()
      Cantella.ArtistProfiles.subscribe()
    end

    %{candidates: %{count: waiting}} = Cantella.Discogs.attention(socket.assigns.current_scope)

    {:ok,
     socket
     |> assign(
       page_title: "Artists",
       discogs_waiting: waiting,
       limit: @step,
       scores: %{},
       photos: %{},
       can_edit: Cantella.Authorization.can?(socket.assigns.current_scope, :edit_library),
       refresh?: false
     )}
  end

  @impl true
  def handle_info({:release_groups, :changed}, socket), do: {:noreply, soft_reload(socket)}

  def handle_info({:artist_profiles, :changed}, socket), do: schedule_reload(socket)
  def handle_info({:scan, _}, socket), do: schedule_reload(socket)
  def handle_info(:activity_changed, socket), do: schedule_reload(socket)
  def handle_info({:progress, _, _}, socket), do: schedule_reload(socket)
  def handle_info(:reload, socket), do: {:noreply, soft_reload(assign(socket, :refresh?, false))}
  def handle_info(_other, socket), do: {:noreply, socket}

  defp schedule_reload(%{assigns: %{refresh?: true}} = socket), do: {:noreply, socket}

  defp schedule_reload(socket) do
    Process.send_after(self(), :reload, 1_200)
    {:noreply, assign(socket, :refresh?, true)}
  end

  defp soft_reload(socket) do
    # Keep the scroll window; drop cached rings so new Artists get scored.
    socket
    |> assign(scores: %{}, limit: max(socket.assigns.limit, @step))
    |> load()
  end

  @impl true
  def handle_params(params, _uri, socket) do
    opts = [
      q: params["q"],
      sort: pick(params["sort"], Keyword.keys(@sorts), :name),
      filter: pick(params["filter"], Keyword.keys(@filters), nil)
    ]

    {:noreply,
     socket
     |> assign(
       opts: opts,
       view: if(params["view"] == "list", do: :list, else: :grid),
       limit: @step,
       scores: %{}
     )
     |> load()}
  end

  defp pick(nil, _allowed, default), do: default

  defp pick(value, allowed, default),
    do: Enum.find(allowed, default, &(Atom.to_string(&1) == value))

  defp load(socket) do
    scope = socket.assigns.current_scope

    {:ok, result} =
      Catalogue.browse_artists(
        scope,
        Keyword.put(socket.assigns.opts, :limit, socket.assigns.limit)
      )

    # Each artist's ring, for those not yet worked out.
    new =
      for e <- result.entries, !Map.has_key?(socket.assigns.scores, e.artist.id), do: e.artist.id

    scores = Map.merge(socket.assigns.scores, Map.new(new, &{&1, nil}))
    scores = Map.merge(scores, Discover.album_scores(scope, new))

    bare = for e <- result.entries, e.releases == 0, do: e.artist
    mains = Cantella.ArtistProfiles.main_names(bare)

    entries =
      Enum.map(result.entries, fn e ->
        main = mains[e.artist.id]

        e
        |> Map.put(:main_name, main && main.name)
        |> Map.put(:credited_albums, main && credited_albums(main, e.artist))
      end)

    assign(socket,
      entries: entries,
      photos: Cantella.ArtistProfiles.photos(Enum.map(result.entries, & &1.artist.id)),
      artist_states: Cantella.Severity.Releases.artists(scope),
      total: result.total,
      letters: result.letters,
      scores: scores
    )
  end

  @impl true
  def handle_event("search", %{"q" => q}, socket),
    do:
      {:noreply,
       push_patch(socket, to: artists_path(socket.assigns.opts, socket.assigns.view, q: q))}

  # Renaming writes tags, so it opens on the preview of what changes.
  def handle_event("rename", %{"artist" => id, "name" => name}, socket),
    do: {:noreply, push_navigate(socket, to: ~p"/artists/#{id}/edit?#{[name: name]}")}

  def handle_event("more", _params, %{assigns: %{total: total, limit: limit}} = socket)
      when limit < total,
      do: {:noreply, socket |> assign(:limit, limit + @step) |> load()}

  def handle_event("more", _params, socket), do: {:noreply, socket}

  def handle_event("jump", %{"letter" => letter}, socket) do
    {:ok, before} =
      Catalogue.artists_before(socket.assigns.current_scope, socket.assigns.opts, letter)

    socket =
      if before + @step > socket.assigns.limit,
        do: socket |> assign(:limit, before + @step) |> load(),
        else: socket

    {:noreply, push_event(socket, "scroll-to", %{id: "letter-#{letter}"})}
  end

  defp artists_path(opts, view, changes) do
    opts = Keyword.merge(opts, changes)

    params =
      [
        q: opts[:q],
        sort: opts[:sort] != :name && opts[:sort],
        filter: opts[:filter],
        view: Keyword.get(changes, :view, view) == :list && :list
      ]
      |> Enum.reject(fn {_key, value} -> value in [nil, false, ""] end)

    ~p"/artists?#{params}"
  end

  defp credited_albums(main, artist),
    do: Cantella.Catalogue.Credits.count_as(main.id, main.name, main.aliases, artist.name)

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        sorts: @sorts,
        filters: @filters,
        sections: sections(assigns.entries),
        letter_counts: Map.new(assigns.letters)
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Browse" icon="hero-user-group">
        Artists
        <:meta>{ngettext("1 artist", "%{count} artists", @total)}</:meta>
        <:actions>
          <.link
            :if={@discogs_waiting > 0}
            navigate={~p"/artists/discogs"}
            id="link-to-discogs"
            class="btn btn-sm"
          >
            <.icon name="hero-link" class="size-4" />
            {ngettext(
              "Match 1 artist to Discogs",
              "Match %{count} artists to Discogs",
              @discogs_waiting
            )}
          </.link>
          <.link
            :if={@can_edit}
            navigate={~p"/artists/add"}
            id="artists-add-artist"
            class="btn btn-sm btn-primary"
          >
            <.icon name="hero-plus" class="size-4" /> Add Artist
          </.link>
        </:actions>
      </.header>

      <.toolbar opts={@opts} view={@view} sorts={@sorts} filters={@filters} />

      <.empty :if={@total == 0 and !filtering?(@opts)} id="artists-empty">
        No Artists yet. They're built from your files' tags after each Scan. <.link
          :if={@can_edit}
          navigate={~p"/artists/add"}
          class="link"
        >Or add one by name</.link>.
      </.empty>
      <.empty :if={@total == 0 and filtering?(@opts)} id="artists-none">
        No artists match. <.link patch={~p"/artists"} class="link">Show them all</.link>
      </.empty>

      <div class="flex gap-4">
        <%!-- A letter with few artists sits beside the next; a long one takes the row. --%>
        <div id="artists" class="flex min-w-0 flex-1 flex-wrap content-start gap-x-10 gap-y-8">
          <.letter_section
            :for={{letter, entries} <- @sections}
            letter={letter}
            entries={entries}
            view={@view}
            count={@letter_counts[letter]}
            scores={@scores}
            photos={@photos}
            artist_states={@artist_states}
            can_edit={@can_edit}
          />

          <div
            :if={length(@entries) < @total}
            id="artists-more"
            phx-hook=".LoadMore"
            data-count={length(@entries)}
            class="basis-full py-8 text-center text-sm text-muted"
          >
            <span class="loading loading-dots loading-sm" />
          </div>
        </div>

        <.letter_rail letters={@letters} />
      </div>
    </Layouts.app>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".LoadMore">
      export default {
        mounted() { this.arm() },
        updated() { this.arm() },
        destroyed() { this.obs && this.obs.disconnect() },
        // One batch each time the dots come near the screen; looks again
        // only once the batch has arrived. Never moves the page itself.
        arm() {
          this.obs && this.obs.disconnect()
          this.obs = new IntersectionObserver(([e]) => {
            if (e.isIntersecting) {
              this.obs.disconnect()
              this.pushEvent("more", {}, () => this.arm())
            }
          }, {rootMargin: "600px"})
          this.obs.observe(this.el)
        }
      }
    </script>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".ScrollTo">
      export default {
        mounted() {
          this.handleEvent("scroll-to", ({id}) =>
            requestAnimationFrame(() => document.getElementById(id)?.scrollIntoView({behavior: "smooth", block: "start"})))
        }
      }
    </script>
    """
  end

  attr :opts, :map, required: true
  attr :view, :atom, required: true
  attr :sorts, :any, required: true
  attr :filters, :any, required: true

  # Search, sort, filter and the grid/list switch, pinned while scrolling.
  defp toolbar(assigns) do
    ~H"""
    <div
      id="artists-toolbar"
      class="sticky top-2 z-20 flex flex-wrap items-center gap-2 rounded-2xl border border-base-300 bg-base-200/85 p-2 shadow-lg backdrop-blur"
    >
      <form id="artists-search" phx-change="search" phx-submit="search" class="min-w-56 flex-1">
        <label class="input input-sm w-full border-base-300 bg-base-100/60">
          <.icon name="hero-magnifying-glass" class="size-4 opacity-60" />
          <input
            type="search"
            name="q"
            value={@opts[:q]}
            placeholder="Search artists"
            phx-debounce="250"
            class="grow"
            autocomplete="off"
          />
        </label>
      </form>

      <div class="dropdown dropdown-end">
        <div tabindex="0" role="button" id="artists-sort" class="btn btn-sm btn-ghost gap-1">
          <.icon name="hero-arrows-up-down" class="size-4" /> {@sorts[@opts[:sort]]}
          <.icon name="hero-chevron-down-mini" class="size-4" />
        </div>
        <ul
          tabindex="0"
          class="dropdown-content menu z-30 mt-2 w-48 rounded-box border border-base-300 bg-base-200 p-2 shadow-lg"
        >
          <li :for={{sort, label} <- @sorts}>
            <.link
              id={"artists-sort-#{sort}"}
              patch={artists_path(@opts, @view, sort: sort)}
              class={@opts[:sort] == sort && "menu-active"}
            >
              {label}
            </.link>
          </li>
        </ul>
      </div>

      <div class="hidden h-6 w-px bg-base-300 sm:block" />

      <.link
        :for={{filter, label} <- @filters}
        id={"artists-filter-#{filter}"}
        patch={
          artists_path(@opts, @view, filter: if(@opts[:filter] == filter, do: nil, else: filter))
        }
        aria-pressed={to_string(@opts[:filter] == filter)}
        title={if @opts[:filter] == filter, do: "Showing only #{label}: click to show all"}
        class={[
          "btn btn-xs gap-1.5 rounded-full transition",
          cond do
            @opts[:filter] == filter -> "btn-active ring-1 ring-base-content/30"
            @opts[:filter] -> "btn-ghost opacity-40 hover:opacity-100"
            true -> "btn-ghost"
          end
        ]}
      >
        {label}
        <.icon
          name="hero-x-mark-mini"
          class={["-mr-1 size-3.5", @opts[:filter] != filter && "invisible"]}
        />
      </.link>

      <div class="ml-auto join">
        <.link
          id="artists-view-grid"
          patch={artists_path(@opts, @view, view: :grid)}
          class={["btn btn-sm join-item btn-square", @view == :grid && "btn-active"]}
          title="Grid"
        >
          <.icon name="hero-squares-2x2" class="size-4" />
        </.link>
        <.link
          id="artists-view-list"
          patch={artists_path(@opts, @view, view: :list)}
          class={["btn btn-sm join-item btn-square", @view == :list && "btn-active"]}
          title="List"
        >
          <.icon name="hero-list-bullet" class="size-4" />
        </.link>
      </div>
    </div>
    """
  end

  attr :letter, :string, default: nil
  attr :entries, :list, required: true
  attr :view, :atom, required: true
  attr :count, :integer, default: nil
  attr :scores, :map, required: true
  attr :photos, :map, default: %{}
  attr :artist_states, :map, default: %{}
  attr :can_edit, :boolean, default: false

  # One letter's artists, as a grid of portraits or a list of rows.
  defp letter_section(assigns) do
    ~H"""
    <section
      id={@letter && "letter-#{@letter}"}
      class={[
        "min-w-0 scroll-mt-24",
        if(@view == :list or !@letter or length(@entries) > 4,
          do: "basis-full",
          else: "flex-none"
        )
      ]}
    >
      <div :if={@letter} class="mb-3 flex items-center gap-3">
        <span class="text-lg font-semibold text-subtle">{@letter}</span>
        <span class="h-px flex-1 bg-base-300" />
        <span class="text-xs tabular-nums text-faint">{@count}</span>
      </div>

      <div :if={@view == :grid} class="flex flex-wrap gap-x-4 gap-y-6">
        <div
          :for={{entry, i} <- Enum.with_index(@entries)}
          id={"artist-#{entry.artist.id}"}
          class="animate-rise group/artist relative w-32 focus-within:z-40 hover:z-40 sm:w-36"
          style={"--i: #{rem(i, 24)}"}
        >
          <.link
            navigate={~p"/artists/#{entry.artist.id}"}
            class="group flex flex-col items-center text-center"
          >
            <.artist_portrait
              name={entry.artist.name}
              hash={@photos[entry.artist.id] || entry.artwork_hash}
              score={@scores[entry.artist.id]}
              count={entry.releases}
              state={@artist_states[entry.artist.id]}
              class="size-24 sm:size-28"
            />
            <p class="mt-3 line-clamp-2 text-sm font-medium group-hover:underline">
              {entry.artist.name}
            </p>
            <.artist_line entry={entry} score={@scores[entry.artist.id]} />
          </.link>
          <.artist_menu
            :if={@can_edit}
            artist={entry.artist}
            class="absolute top-0 right-1 opacity-0 group-hover/artist:opacity-100 focus-within:opacity-100"
          />
        </div>
      </div>

      <ul :if={@view == :list} class="row-list">
        <li
          :for={entry <- @entries}
          id={"artist-#{entry.artist.id}"}
          class="group/artist relative flex items-center pr-2 hover:bg-base-200/60 focus-within:z-40"
        >
          <.link
            navigate={~p"/artists/#{entry.artist.id}"}
            class="flex min-w-0 flex-1 items-center gap-3 px-3 py-2"
          >
            <.artist_portrait
              name={entry.artist.name}
              hash={@photos[entry.artist.id] || entry.artwork_hash}
              state={@artist_states[entry.artist.id]}
              class="size-10"
              text="text-sm"
            />
            <span class="min-w-0 flex-1 truncate font-medium">{entry.artist.name}</span>
            <.artist_line entry={entry} score={@scores[entry.artist.id]} />
          </.link>
          <.artist_menu
            :if={@can_edit}
            artist={entry.artist}
            class="opacity-0 group-hover/artist:opacity-100 focus-within:opacity-100"
          />
        </li>
      </ul>
    </section>
    """
  end

  attr :letters, :list, required: true

  # The A–Z strip down the side that jumps to a letter.
  defp letter_rail(assigns) do
    ~H"""
    <nav
      :if={@letters != []}
      id="artists-rail"
      phx-hook=".ScrollTo"
      aria-label="Jump to a letter"
      class="sticky top-24 hidden h-fit flex-col items-center gap-0.5 rounded-full border border-base-300 bg-base-200/70 px-1 py-2 text-[11px] font-semibold text-muted md:flex"
    >
      <button
        :for={{letter, _count} <- @letters}
        type="button"
        phx-click="jump"
        phx-value-letter={letter}
        class="grid size-5 place-items-center rounded-full hover:bg-primary hover:text-primary-content"
      >
        {letter}
      </button>
    </nav>
    """
  end

  attr :artist, :map, required: true
  attr :class, :any, default: nil

  # An artist's quick actions, from a button that shows on hover or focus.
  defp artist_menu(assigns) do
    ~H"""
    <div class={["dropdown dropdown-end z-20 transition-opacity", @class]}>
      <div
        tabindex="0"
        role="button"
        id={"artist-menu-#{@artist.id}"}
        class="btn btn-circle btn-xs border-base-300 bg-base-200/90 shadow-md backdrop-blur hover:border-primary"
        aria-label={"Actions for #{@artist.name}"}
      >
        <.icon name="hero-ellipsis-horizontal" class="size-4" />
      </div>
      <div
        tabindex="0"
        class="dropdown-content z-30 mt-1 w-64 rounded-box border border-base-300 bg-base-200 p-2 text-left shadow-xl"
      >
        <p class="truncate px-2 pt-1 pb-2 text-xs font-semibold text-muted">{@artist.name}</p>
        <form
          id={"artist-rename-#{@artist.id}"}
          phx-submit="rename"
          class="flex items-center gap-1 px-1 pb-2"
        >
          <input type="hidden" name="artist" value={@artist.id} />
          <input
            type="text"
            name="name"
            value={@artist.name}
            aria-label="New name"
            class="input input-xs min-w-0 flex-1"
            autocomplete="off"
          />
          <button class="btn btn-xs btn-primary" title="Preview the rename">Rename</button>
        </form>
        <ul class="menu menu-sm w-full p-0">
          <li>
            <.link navigate={~p"/artists/#{@artist.id}/split"} id={"artist-split-#{@artist.id}"}>
              <.icon name="hero-scissors" class="size-4" /> Split artist…
            </.link>
          </li>
          <li>
            <.link navigate={~p"/artists/#{@artist.id}/revert"}>
              <.icon name="hero-arrow-uturn-left" class="size-4" /> Revert tags…
            </.link>
          </li>
          <li>
            <.link navigate={~p"/artists/#{@artist.id}?tab=discography"}>
              <.icon name="hero-queue-list" class="size-4" /> Discography
            </.link>
          </li>
          <li>
            <.link navigate={~p"/artists/#{@artist.id}?tab=related"}>
              <.icon name="hero-sparkles" class="size-4" /> Related artists
            </.link>
          </li>
        </ul>
      </div>
    </div>
    """
  end

  attr :entry, :map, required: true
  attr :score, :map, default: nil

  defp artist_line(assigns) do
    ~H"""
    <p class="text-xs text-muted">
      <span :if={@entry.releases > 0}>
        {ngettext("1 album", "%{count} albums", @entry.releases)}
      </span>
      <span :if={@entry.releases == 0 and @entry.main_name}>
        <span :if={@entry.credited_albums > 0}>
          {ngettext("1 album", "%{count} albums", @entry.credited_albums)} ·
        </span>
        Another name for {@entry.main_name}
      </span>
      <span :if={@entry.releases == 0 and !@entry.main_name}>On other artists' albums</span>
      <span
        :if={@score}
        id={"score-#{@entry.artist.id}"}
        title="Studio albums held of their Discography"
      >
        · {@score.owned} of {@score.total}
      </span>
    </p>
    """
  end

  # The entries in runs of one letter, when sorted by name; one run otherwise.
  defp sections(entries) do
    entries
    |> Enum.chunk_by(& &1.letter)
    |> Enum.map(&{hd(&1).letter || nil, &1})
  end

  defp filtering?(opts), do: opts[:q] not in [nil, ""] or opts[:filter] != nil
end
