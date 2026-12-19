defmodule CantellaWeb.DiscogsComponents do
  @moduledoc "External Links to Discogs, as artist and release pages show them."
  use CantellaWeb, :html

  import CantellaWeb.CatalogueComponents, only: [cover: 1, cover_grid: 1, release_card: 1]

  alias Cantella.Discogs
  alias Cantella.Discogs.{Checklist, Collection, Completionist}
  alias CantellaWeb.Format

  attr :link, :any, required: true, doc: "the Release's Discogs Master ExternalLink"
  attr :release_id, :string, required: true
  attr :can_edit, :boolean, default: false

  @doc "The Master a Release is linked to when its edition isn't known."
  def discogs_master_link(assigns) do
    ~H"""
    <div id="discogs-master-link" class="space-y-1 text-sm">
      <div class="flex flex-wrap items-center gap-x-3 gap-y-1">
        <a
          href={Discogs.Masters.url(@link)}
          target="_blank"
          rel="noopener"
          class="link font-medium"
        >
          <.icon name="hero-arrow-top-right-on-square" class="size-4" />
          {@link.name || "This album"} on Discogs (the master)
        </a>
        <button
          :if={@can_edit}
          id="discogs-master-unlink"
          phx-click="master-unlink"
          class="btn btn-xs btn-ghost"
        >
          Unlink
        </button>
        <CantellaWeb.MusicBrainzComponents.look_again
          :if={@can_edit}
          id="discogs-master-look-again"
          release_id={@release_id}
          source="discogs"
        />
      </div>
      <p class="text-muted">
        Cantella knows which album this is on Discogs, but not which edition (which pressing). So
        it only uses what's true of the album: its title, artist, original year, genres and
        track list. If you find out the edition, pick it below.
      </p>
    </div>
    """
  end

  attr :link, :any, required: true, doc: "the linked ExternalLink"
  attr :can_edit, :boolean, default: false

  def discogs_link(assigns) do
    ~H"""
    <div id="discogs-link" class="flex flex-wrap items-center gap-x-3 gap-y-1 text-sm">
      <a href={Discogs.url(@link)} target="_blank" rel="noopener" class="link font-medium">
        <.icon name="hero-arrow-top-right-on-square" class="size-4" />
        {@link.name || "Discogs #{@link.subject_type} #{@link.external_id}"} on Discogs
      </a>
      <span id="discogs-link-origin" class="text-xs text-muted">{origin(@link)}</span>
      <button
        :if={@can_edit}
        id="discogs-unlink"
        phx-click="discogs-unlink"
        phx-value-id={@link.id}
        data-confirm="Unlink this from Discogs? Cantella won't link it again by itself."
        class="btn btn-xs btn-ghost"
      >
        Unlink
      </button>
    </div>
    """
  end

  attr :conflict, :any, required: true
  attr :current, :any, required: true
  attr :can_edit, :boolean, default: false

  def discogs_conflict(assigns) do
    ~H"""
    <div id="discogs-conflict" class="alert alert-warning text-sm">
      <.icon name="hero-exclamation-triangle" class="size-5" />
      <div class="flex-1">
        Your tags say this is
        <a href={Discogs.url(@conflict)} target="_blank" rel="noopener" class="link">
          {@conflict.name || @conflict.external_id}
        </a>
        on Discogs, but it's linked to <a
          :if={@current}
          href={Discogs.url(@current)}
          target="_blank"
          rel="noopener"
          class="link"
        >
          {@current.name || @current.external_id}
        </a>.
      </div>
      <div :if={@can_edit} class="flex gap-2">
        <button
          id="discogs-use-tags"
          phx-click="discogs-resolve"
          phx-value-id={@conflict.id}
          phx-value-choice="use"
          class="btn btn-sm"
        >
          Use the tags' link
        </button>
        <button
          id="discogs-keep"
          phx-click="discogs-resolve"
          phx-value-id={@conflict.id}
          phx-value-choice="keep"
          class="btn btn-sm btn-ghost"
        >
          Keep this one
        </button>
      </div>
    </div>
    """
  end

  attr :conflict, :any, required: true, doc: "a `Cantella.LinkConflicts` row"
  attr :current, :any, required: true
  attr :can_edit, :boolean, default: false

  def discogs_artist_conflict(assigns) do
    ~H"""
    <div id="discogs-conflict" class="panel space-y-2 border-warning">
      <p class="font-medium">
        <.icon name="hero-exclamation-triangle" class="size-5 text-warning" />
        Your tags and the Discogs link disagree
      </p>
      <CantellaWeb.LinkConflictComponents.conflict_detail
        id="discogs-conflict-detail"
        source="discogs"
        row={@conflict}
      >
        <:use_action>
          <button
            :if={@can_edit}
            id="discogs-use-tags"
            phx-click="discogs-resolve"
            phx-value-id={@conflict.link.id}
            phx-value-choice="use"
            class="btn btn-sm btn-primary"
          >
            Use the tags' artist: “{@conflict.link.name || @conflict.link.external_id}”
          </button>
        </:use_action>
        <:keep_action>
          <button
            :if={@can_edit}
            id="discogs-keep"
            phx-click="discogs-resolve"
            phx-value-id={@conflict.link.id}
            phx-value-choice="keep"
            class="btn btn-sm"
          >
            Keep the link: “{@current && (@current.name || @current.external_id)}”
          </button>
        </:keep_action>
      </CantellaWeb.LinkConflictComponents.conflict_detail>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :artist, :any, required: true
  attr :release_count, :integer, required: true
  attr :search, :any, required: true
  attr :title, :boolean, default: true, doc: "ask which Discogs artist this is"
  attr :heading, :boolean, default: true, doc: "false when the page gives the Artist its own"
  attr :collapse_tools, :boolean, default: false, doc: "fold Search again and paste away"

  @doc "An Artist's Candidates to choose from, with Search again and paste a link."
  def candidate_picker(assigns) do
    ~H"""
    <section id={@id} class="space-y-3 panel">
      <h2 :if={@heading and @title} class="text-sm font-semibold">
        Which {@artist.name} is this on Discogs?
      </h2>
      <h2 :if={@heading and !@title} class="font-semibold">
        <.link navigate={~p"/artists/#{@artist.id}"} class="hover:underline">{@artist.name}</.link>
        <span class="text-xs font-normal text-muted">
          · {ngettext("1 Release", "%{count} Releases", @release_count)}
        </span>
      </h2>

      <p
        :if={is_nil(@search) or is_nil(@search.searched_at)}
        id={"#{@id}-searching"}
        class="text-sm text-muted"
      >
        <span class="loading loading-spinner loading-xs" /> Looking on Discogs…
      </p>

      <%= if @search && @search.searched_at do %>
        <p
          :if={@search.candidates == [] or @search.dismissed_at}
          id={"#{@id}-none"}
          class="text-sm text-muted"
        >
          {if @search.dismissed_at,
            do: "None of the suggestions were right.",
            else: "Discogs found nothing for \"#{@search.query}\"."} Search again or paste a link.
        </p>

        <ul :if={!@search.dismissed_at and @search.candidates != []} class="space-y-2">
          <li
            :for={candidate <- @search.candidates}
            id={"discogs-candidate-#{candidate.id}"}
            class="flex items-start gap-3"
          >
            <img
              :if={candidate.image_url}
              src={candidate.image_url}
              alt=""
              class="size-12 shrink-0 rounded object-cover"
              referrerpolicy="no-referrer"
            />
            <div :if={!candidate.image_url} class="size-12 shrink-0 rounded bg-base-200" />
            <div class="min-w-0 flex-1 text-sm">
              <p>
                <a
                  href={Discogs.url(candidate)}
                  target="_blank"
                  rel="noopener"
                  class="link font-medium"
                >
                  {candidate.name}
                </a>
                <span class="text-xs text-subtle">
                  · {candidate.overlap} of your {ngettext(
                    "1 Release",
                    "%{count} Releases",
                    @release_count
                  )}
                </span>
              </p>
              <p
                :if={candidate.rejection}
                id={"discogs-candidate-#{candidate.id}-rejected"}
                class="text-xs text-warning"
              >
                {if candidate.rejection == :unlinked,
                  do: "You unlinked this before.",
                  else: "You chose None of these for this before."}
              </p>
              <CantellaWeb.EditionComponents.match_badge score={
                candidate_score(candidate, @release_count)
              } />
              <p :if={candidate.profile} class="line-clamp-2 text-xs text-muted">
                {candidate.profile}
              </p>
            </div>
            <button
              phx-click="discogs-confirm"
              phx-value-id={candidate.id}
              class="btn btn-sm btn-primary shrink-0"
            >
              Yes, this is them
            </button>
          </li>
        </ul>
      <% end %>

      <button
        :if={@search && @search.searched_at && !@search.dismissed_at && @search.candidates != []}
        id={"#{@id}-dismiss"}
        phx-click="discogs-dismiss"
        phx-value-artist={@artist.id}
        class="btn btn-sm btn-ghost"
      >
        None of these are right
      </button>

      <details open={!@collapse_tools} class="group">
        <summary
          :if={@collapse_tools}
          class="cursor-pointer text-xs text-muted hover:text-base-content"
        >
          Not them? Search again or paste a link
        </summary>
        <div class="flex flex-wrap gap-3 group-open:pt-2">
          <form id={"#{@id}-search-form"} phx-submit="discogs-search" class="join">
            <input type="hidden" name="artist" value={@artist.id} />
            <input
              name="query"
              value={(@search && @search.query) || @artist.name}
              class="input input-sm join-item"
              aria-label="Search Discogs for"
            />
            <button class="btn btn-sm join-item">Search again</button>
          </form>
          <form id={"#{@id}-add-form"} phx-submit="discogs-add" class="join">
            <input type="hidden" name="artist" value={@artist.id} />
            <span class="join-item flex items-center bg-base-200 px-2 text-xs text-muted">
              Know which? Paste its link
            </span>
            <input
              name="url"
              placeholder="https://www.discogs.com/artist/…"
              class="input input-sm join-item"
              aria-label="Discogs artist link"
            />
            <button class="btn btn-sm join-item">Use this link</button>
          </form>
        </div>
      </details>
    </section>
    """
  end

  # How many of your Releases the Discogs artist has, as a share.
  defp candidate_score(%{overlap: overlap}, release_count)
       when is_integer(overlap) and is_integer(release_count) and release_count > 0,
       do: min(100, round(overlap * 100 / release_count))

  defp candidate_score(_candidate, _release_count), do: nil

  attr :checklist, :map, required: true
  attr :artist, :any, required: true
  attr :can_edit, :boolean, default: false
  attr :can_search, :boolean, default: false, doc: "offer Manual search on what's missing (#119)"
  attr :wanted, :map, default: %{}, doc: "Wanted entries by `{type, id, edition_id}` (#121)"
  attr :selecting, :boolean, default: false
  attr :selected, :any, default: MapSet.new(), doc: "the `type:id` keys of the selected entries"

  @doc "A linked Artist's Discography: owned items with your covers, missing ones dimmed."
  def discography(assigns) do
    ~H"""
    <section id="discography" class="space-y-6">
      <div class="flex flex-wrap items-center gap-x-3 gap-y-1 text-sm text-subtle">
        <span id="discography-score" class="font-semibold text-base-content">
          {@checklist.score.owned + Map.get(@checklist.score, :collected, 0)} of {@checklist.score.total}
        </span>
        <span :if={Map.get(@checklist.score, :collected, 0) > 0} id="discography-collected">
          ({@checklist.score.owned} as files, {@checklist.score.collected} in your collection)
        </span>
        <span id="discography-sources">
          on {Enum.map_join(@checklist.sources, " and ", &Cantella.Editions.source_name/1)}
        </span>
        <span :if={@checklist.score[:editions]} id="discography-editions">
          ·
          <span class="font-semibold text-base-content">
            {@checklist.score.editions.owned} of {@checklist.score.editions.total}
          </span>
          editions
        </span>
        <span :if={@checklist.discography.refreshed_at}>
          · refreshed {Format.datetime(@checklist.discography.refreshed_at)}
        </span>
        <span :if={@checklist.refreshing} id="discography-refreshing">
          · <span class="loading loading-spinner loading-xs" /> fetching…
        </span>
        <button
          :if={@can_edit and !@checklist.refreshing}
          id="discography-refresh"
          phx-click="discogs-refresh"
          phx-value-artist={@artist.id}
          class="btn btn-xs btn-ghost"
        >
          <.icon name="hero-arrow-path" class="size-3" /> Refresh now
        </button>
        <button
          id="discography-select"
          phx-click="dg-select-mode"
          class={["btn btn-xs ml-auto gap-1", if(@selecting, do: "btn-active", else: "btn-ghost")]}
        >
          <.icon name="hero-check-circle" class="size-3.5" />
          {if @selecting, do: "Done", else: "Select"}
        </button>
      </div>

      <section :for={{kind, entries} <- @checklist.sections} id={"discography-#{kind || "unsorted"}"}>
        <h2 class="mb-3 font-semibold">{kind_heading(kind)}</h2>
        <.cover_grid id={"discography-#{kind || "unsorted"}-items"}>
          <%= for entry <- entries do %>
            <div
              :if={entry.owned != []}
              id={"item-#{entry.item.item_type}-#{entry.item.discogs_id}"}
              data-owned
              class="relative min-w-0"
            >
              <.select_box :if={@selecting} entry={entry} selected={@selected} />
              <.release_card
                release={hd(entry.owned)}
                show_artist={false}
                media={collected_media(entry)}
              />
              <.your_discogs entry={entry} />
              <div
                :if={entry.item.item_type in ["master", "release-group"]}
                class="mt-1 flex justify-end"
              >
                <.entry_menu
                  entry={entry}
                  artist={@artist}
                  can_edit={@can_edit}
                  can_search={false}
                  wanted={nil}
                />
              </div>
            </div>
            <div
              :if={entry.owned == []}
              id={"item-#{entry.item.item_type}-#{entry.item.discogs_id}"}
              data-missing
              data-collected={Cantella.Discogs.Checklist.collected?(entry)}
              class={["relative min-w-0", entry.not_interested && "opacity-40"]}
            >
              <.select_box :if={@selecting} entry={entry} selected={@selected} />
              <.link
                navigate={
                  ~p"/artists/#{@artist.id}/albums/#{entry.item.item_type}/#{entry.item.discogs_id}"
                }
                class="group block"
                title={
                  if Cantella.Discogs.Checklist.collected?(entry),
                    do: "On your shelf, not in your library.",
                    else: "Not in your library."
                }
              >
                <.cover
                  src={entry.item.thumb}
                  alt={entry.item.title}
                  media={collected_media(entry)}
                  dimmed={!Cantella.Discogs.Checklist.collected?(entry)}
                  class="bg-base-200"
                />
                <p class="mt-2 truncate text-sm text-subtle group-hover:underline">
                  {entry.item.title}
                </p>
              </.link>
              <div class="flex items-center gap-1 text-xs text-faint">
                <span :if={entry.item.year}>{entry.item.year}</span>
                <span
                  :if={entry.only}
                  id={"item-#{entry.item.item_type}-#{entry.item.discogs_id}-only"}
                  class="badge badge-ghost badge-xs"
                >
                  {Cantella.Editions.source_name(entry.only)} only
                </span>
                <.link
                  :for={release <- entry.uncatalogued}
                  navigate={~p"/releases/#{release.id}"}
                  data-uncatalogued={release.id}
                  title="Yours, but not an edition: it isn't counted."
                  class="badge badge-info badge-soft badge-xs"
                >
                  {Cantella.Catalogue.Uncatalogued.label(release.uncatalogued_kind)}
                </.link>
                <span :if={entry.not_interested}>· Not interested</span>
                <.icon
                  :if={Cantella.Acquisition.Wanting.entry_wanted(@wanted, entry)}
                  name="hero-star-solid"
                  class="size-3 text-primary"
                />
                <span class="ml-auto">
                  <.entry_menu
                    entry={entry}
                    artist={@artist}
                    can_edit={@can_edit}
                    can_search={@can_search}
                    wanted={Cantella.Acquisition.Wanting.entry_wanted(@wanted, entry)}
                  />
                </span>
              </div>
              <.your_discogs entry={entry} />
            </div>
            <.editions
              :if={entry.tracked}
              entry={entry}
              artist={@artist}
              can_search={@can_search}
              wanted={@wanted}
            />
          <% end %>
        </.cover_grid>
      </section>

      <section :if={@checklist.unmatched != []} id="discography-unmatched" class="space-y-2">
        <h2 class="font-semibold">Your Releases not matched</h2>
        <p class="text-xs text-muted">
          These don't match exactly one item in the Discography by title.
        </p>
        <ul class="row-list">
          <li
            :for={release <- @checklist.unmatched}
            id={"unmatched-#{release.id}"}
            class="flex flex-wrap items-center gap-3 px-4 py-2 text-sm"
          >
            <.link navigate={~p"/releases/#{release.id}"} class="flex-1 hover:underline">
              {release.title}
              <span :if={release.year} class="text-xs text-muted">· {release.year}</span>
            </.link>
            <form :if={@can_edit} phx-submit="discogs-match" class="join">
              <input type="hidden" name="release" value={release.id} />
              <select name="item" class="select select-sm join-item" aria-label="Match to">
                <option value="">Match to…</option>
                <option
                  :for={entry <- Enum.flat_map(@checklist.sections, &elem(&1, 1))}
                  value={"#{entry.item.item_type}:#{entry.item.discogs_id}"}
                >
                  {entry.item.title}{entry.item.year && " (#{entry.item.year})"}
                </option>
              </select>
              <button class="btn btn-sm join-item">Match</button>
            </form>
            <button
              :if={@can_edit}
              phx-click="discogs-not-on-discogs"
              phx-value-release={release.id}
              class="btn btn-sm btn-ghost"
            >
              Not on Discogs
            </button>
          </li>
        </ul>
      </section>
    </section>
    """
  end

  attr :level, :string, required: true, doc: "\"artist\" or \"master\""
  attr :subject, :string, required: true, doc: "the artist's id, or the album's Discogs id"
  attr :value, :atom, required: true, doc: ":inherit, :on or :off"

  attr :effective, :boolean,
    default: false,
    doc: "whether it's on in effect, shown beside default"

  @doc """
  A Completionist setting, as a pill that opens its three choices: track
  every edition of an artist's albums, or of one album, or not.
  """
  def completionist_pill(assigns) do
    assigns = assign(assigns, :of, if(assigns.level == "artist", do: "artist", else: "album"))

    ~H"""
    <div class="dropdown">
      <button
        type="button"
        tabindex="0"
        id={"completionist-#{@level}"}
        class={[
          "badge cursor-pointer gap-1.5",
          if(@value == :on,
            do: "border-primary/40 bg-primary/10 text-primary",
            else: "badge-ghost hover:border-base-content/40"
          )
        ]}
      >
        <.icon name="hero-square-3-stack-3d-mini" class="size-3.5" /> Completionist
        <span class="font-semibold">
          {case @value do
            :on -> "on"
            :off -> "off"
            :inherit -> if(@effective, do: "default (on)", else: "default (off)")
          end}
        </span>
      </button>
      <div
        tabindex="0"
        class="dropdown-content z-30 mt-2 w-72 rounded-box border border-base-300 bg-base-200 p-3 text-left shadow-lg"
      >
        <p class="mb-2 text-sm text-subtle">
          Track every edition, not just the album. An edition counts as owned when one of your
          Releases is linked to exactly it.
        </p>
        <ul class="menu menu-sm p-0">
          <li :for={{value, label} <- choices(@level)}>
            <button
              type="button"
              id={"completionist-#{@level}-#{value}"}
              phx-click="discogs-completionist"
              phx-value-level={@level}
              phx-value-subject={@subject}
              phx-value-choice={value}
              class={@value == value && "menu-active"}
            >
              {label}
              <.icon :if={@value == value} name="hero-check" class="ml-auto size-4" />
            </button>
          </li>
        </ul>
      </div>
    </div>
    """
  end

  defp choices("artist"),
    do: [
      inherit: "Your default (Your settings)",
      on: "On for this artist",
      off: "Off for this artist"
    ]

  defp choices("master"),
    do: [inherit: "The artist's setting", on: "On for this album", off: "Off for this album"]

  @doc "The key an entry is selected by."
  def entry_key(entry), do: "#{entry.item.item_type}:#{entry.item.discogs_id}"

  attr :entry, :map, required: true
  attr :selected, :any, required: true

  # While selecting, a layer over the whole album: a click selects it rather
  # than opening it. It sits over the card, so nothing moves.
  defp select_box(assigns) do
    assigns = assign(assigns, :on, MapSet.member?(assigns.selected, entry_key(assigns.entry)))

    ~H"""
    <button
      type="button"
      id={"select-#{@entry.item.item_type}-#{@entry.item.discogs_id}"}
      phx-click="dg-select"
      phx-value-key={entry_key(@entry)}
      aria-pressed={to_string(@on)}
      aria-label={"Select #{@entry.item.title}"}
      class={[
        "group/select absolute -inset-1.5 z-10 cursor-pointer rounded-box transition",
        if(@on,
          do: "bg-primary/15 ring-2 ring-primary",
          else: "hover:bg-base-content/5 hover:ring-1 hover:ring-base-content/20"
        )
      ]}
    >
      <span class={[
        "absolute left-3.5 top-3.5 grid size-6 place-items-center rounded-full border-2 shadow-md transition",
        if(@on,
          do: "border-primary bg-primary text-primary-content",
          else: "border-white/80 bg-black/40 text-transparent group-hover/select:text-white/70"
        )
      ]}>
        <.icon name="hero-check-mini" class="size-4" />
      </span>
    </button>
    """
  end

  attr :entry, :map, required: true
  attr :artist, :any, required: true
  attr :can_edit, :boolean, default: false
  attr :can_search, :boolean, default: false
  attr :wanted, :any, default: nil

  # An album's rarely-used actions, kept behind one ⋯ so the grid stays quiet.
  defp entry_menu(assigns) do
    item = assigns.entry.item
    assigns = assign(assigns, item: item, master?: item.item_type in ["master", "release-group"])

    ~H"""
    <div class="dropdown dropdown-end">
      <button
        type="button"
        tabindex="0"
        id={"menu-#{@item.item_type}-#{@item.discogs_id}"}
        class="btn btn-ghost btn-xs btn-square text-faint hover:text-base-content"
        aria-label={"Options for #{@item.title}"}
      >
        <.icon name="hero-ellipsis-horizontal" class="size-4" />
      </button>
      <ul
        tabindex="0"
        class="dropdown-content menu menu-sm z-30 w-60 rounded-box border border-base-300 bg-base-100 p-1 shadow-lg"
      >
        <li :if={@can_search and @entry.owned == []}>
          <.want_button
            id={"want-#{@item.item_type}-#{@item.discogs_id}"}
            item={@item}
            wanted={@wanted}
            class="btn-block justify-start"
          />
        </li>
        <li :if={@can_search and @entry.owned == []}>
          <.link
            id={"search-#{@item.item_type}-#{@item.discogs_id}"}
            navigate={search_path(@artist, @item)}
          >
            <.icon name="hero-magnifying-glass" class="size-4" /> Manual search
          </.link>
        </li>
        <li :if={@entry.owned == []}>
          <button
            type="button"
            phx-click="discogs-not-interested"
            phx-value-type={@item.item_type}
            phx-value-id={@item.discogs_id}
            phx-value-skip={to_string(!@entry.not_interested)}
          >
            <.icon name="hero-eye-slash" class="size-4" />
            {if @entry.not_interested, do: "Undo", else: "Not interested"}
          </button>
        </li>
        <li :if={@master?} class="menu-title mt-1">Completionist</li>
        <li
          :for={{value, label} <- [inherit: "Artist's setting", on: "On", off: "Off"]}
          :if={@master?}
        >
          <button
            type="button"
            id={"completionist-#{@item.item_type}-#{@item.discogs_id}-#{value}"}
            phx-click="discogs-completionist"
            phx-value-level="master"
            phx-value-subject={@item.discogs_id}
            phx-value-choice={value}
            class={@entry.completionist == value && "menu-active"}
          >
            {label}
            <.icon :if={@entry.completionist == value} name="hero-check" class="ml-auto size-4" />
          </button>
        </li>
      </ul>
    </div>
    """
  end

  attr :count, :integer, required: true
  attr :can_search, :boolean, default: false

  @doc "What can be done to the selected Discography entries at once."
  def selection_bar(assigns) do
    ~H"""
    <div
      :if={@count > 0}
      class="pointer-events-none fixed inset-x-0 bottom-16 z-30 flex justify-center px-4 lg:bottom-16 lg:left-(--sidebar-room) lg:right-3"
    >
      <div
        id="discography-selection"
        class="pointer-events-auto flex max-w-full flex-wrap items-center gap-2 rounded-2xl border border-base-300 bg-base-200/90 p-2 shadow-2xl backdrop-blur"
      >
        <span class="px-2 text-sm font-medium">{@count} selected</span>
        <button
          :if={@can_search}
          id="bulk-want"
          phx-click="dg-bulk"
          phx-value-action="want"
          class="btn btn-sm btn-primary"
        >
          <.icon name="hero-star" class="size-4" /> Want
        </button>
        <button
          :if={@can_search}
          id="bulk-unwant"
          phx-click="dg-bulk"
          phx-value-action="unwant"
          class="btn btn-sm btn-ghost"
        >
          Stop wanting
        </button>
        <button
          id="bulk-skip"
          phx-click="dg-bulk"
          phx-value-action="skip"
          class="btn btn-sm btn-ghost"
        >
          <.icon name="hero-eye-slash" class="size-4" /> Not interested
        </button>
        <button
          id="bulk-unskip"
          phx-click="dg-bulk"
          phx-value-action="unskip"
          class="btn btn-sm btn-ghost"
        >
          Count again
        </button>
        <div class="dropdown dropdown-top">
          <button type="button" tabindex="0" id="bulk-editions" class="btn btn-sm btn-ghost">
            Completionist <.icon name="hero-chevron-up-mini" class="size-4" />
          </button>
          <ul
            tabindex="0"
            class="dropdown-content menu menu-sm z-30 mb-1 w-44 rounded-box border border-base-300 bg-base-100 p-1 shadow-lg"
          >
            <li :for={{value, label} <- [on: "On", off: "Off", inherit: "Artist's setting"]}>
              <button
                type="button"
                id={"bulk-editions-#{value}"}
                phx-click="dg-bulk"
                phx-value-action={"editions-#{value}"}
              >
                {label}
              </button>
            </li>
          </ul>
        </div>
        <button id="bulk-clear" phx-click="dg-select-clear" class="btn btn-sm btn-ghost">
          Clear
        </button>
      </div>
    </div>
    """
  end

  # The kinds of media the User owns an entry on, from their Discogs collection.
  defp collected_media(entry) do
    entry
    |> Map.get(:discogs_lists, %{collection: []})
    |> Map.get(:collection, [])
    |> Enum.flat_map(&Collection.media/1)
    |> Enum.uniq()
  end

  attr :entry, :map, required: true

  # Wantlist only — collection is already shown as media icons on the cover.
  def your_discogs(assigns) do
    lists = Map.get(assigns.entry, :discogs_lists, %{collection: [], wantlist: []})

    assigns =
      assign(assigns,
        id: "item-#{assigns.entry.item.item_type}-#{assigns.entry.item.discogs_id}",
        wanted: lists.wantlist != []
      )

    ~H"""
    <p :if={@wanted} class="mt-1 flex flex-wrap gap-1">
      <.link
        id={"#{@id}-wantlist"}
        navigate={~p"/your-discogs?list=wantlist"}
        class="badge badge-warning badge-soft badge-xs"
      >
        On your wantlist
      </.link>
    </p>
    """
  end

  attr :entry, :map, required: true
  attr :artist, :any, required: true
  attr :can_search, :boolean, default: false
  attr :wanted, :map, default: %{}

  # A tracked Master's versions: owned only through an exact link, the
  # rest missing.
  def editions(assigns) do
    ~H"""
    <div
      id={"editions-#{@entry.item.discogs_id}"}
      class="col-span-2 space-y-1 text-xs sm:col-span-3 md:col-span-4 xl:col-span-6"
      data-tracked={@entry.tracked}
    >
      <p :if={@entry.tracked and is_nil(@entry.versions)} class="text-muted">
        <span class="loading loading-spinner loading-xs" /> Fetching its editions…
      </p>
      <div :if={@entry.versions} class="space-y-2">
        <p class="text-sm">
          <span id={"edition-score-#{@entry.item.discogs_id}"} class="font-semibold">
            {@entry.edition_score.owned} of {@entry.edition_score.total} editions
          </span>
          of {@entry.item.title}
        </p>
        <p
          :for={release <- Map.get(@entry, :uncatalogued, [])}
          id={"uncatalogued-#{release.id}"}
          class="text-subtle"
        >
          <.link navigate={~p"/releases/#{release.id}"} class="link">{release.title}</.link>
          is yours too: {Cantella.Catalogue.Uncatalogued.label(release.uncatalogued_kind)
          |> String.downcase()}, not counted as an edition.
        </p>
        <p :for={release <- @entry.unsure} id={"unsure-#{release.id}"} class="text-warning">
          <.link navigate={~p"/releases/#{release.id}"} class="link">{release.title}</.link>
          is yours, but which version? Find your edition on its page.
        </p>
        <ul class="space-y-2">
          <li
            :for={row <- @entry.versions}
            id={"version-#{row.dom}"}
            data-owned={row.owned != []}
            class={[
              "rounded-box border border-base-300/70 bg-base-200/30",
              row.owned == [] && "text-muted",
              row.not_interested && row.owned == [] && "opacity-50"
            ]}
          >
            <details class="group">
              <summary class="flex cursor-pointer list-none items-center gap-3 p-2.5 [&::-webkit-details-marker]:hidden">
                <.cover
                  hash={row.owned |> List.first() |> then(&(&1 && &1.artwork_hash))}
                  src={Map.get(row.version, :thumb)}
                  alt={version_line(row.version)}
                  dimmed={row.owned == []}
                  class="size-14 shrink-0"
                />
                <div class="min-w-0 flex-1">
                  <p class="truncate text-sm font-medium text-base-content">
                    {version_formats(row.version)}
                    <span :if={row.version.year} class="font-normal text-muted">
                      · {row.version.year}
                    </span>
                  </p>
                  <p class="truncate text-xs text-muted">
                    {version_label(row.version)}
                    <span :if={row.version.country}>· {row.version.country}</span>
                  </p>
                </div>
                <span :if={row.owned != []} class="badge badge-success badge-soft badge-sm">
                  <.icon name="hero-check-mini" class="size-3" /> Yours
                </span>
                <span :if={row.owned == [] and row.not_interested} class="badge badge-ghost badge-sm">
                  Not interested
                </span>
                <span
                  :if={row.owned == [] and !row.not_interested}
                  class="badge badge-ghost badge-sm"
                >
                  Missing
                </span>
                <.icon
                  name="hero-chevron-down-mini"
                  class="size-4 shrink-0 text-faint transition-transform group-open:rotate-180"
                />
              </summary>

              <div class="space-y-3 border-t border-base-300/70 p-3 text-sm">
                <.facts>
                  <:fact :if={row.version.formats != []} label="Format">
                    {row.version.formats |> Enum.uniq() |> Enum.join(" + ")}
                  </:fact>
                  <:fact :if={version_label(row.version) != ""} label="Label">
                    {version_label(row.version)}
                  </:fact>
                  <:fact :if={row.version.country} label="Country">{row.version.country}</:fact>
                  <:fact :if={row.version.year} label="Year">{row.version.year}</:fact>
                  <:fact label="Listed on">
                    {Enum.map_join(row.sources, " and ", &Cantella.Editions.source_name/1)}
                    <span :if={row.only} id={"version-#{row.dom}-only"} class="text-faint">
                      ({Cantella.Editions.source_name(row.only)} only)
                    </span>
                  </:fact>
                  <:fact :if={row.owned != []} label="In your library">
                    <.link
                      :for={release <- row.owned}
                      navigate={~p"/releases/#{release.id}"}
                      class="link mr-2"
                    >
                      {release.title}
                    </.link>
                  </:fact>
                </.facts>

                <div class="flex flex-wrap items-center gap-2">
                  <.link
                    navigate={version_page(@artist, @entry, row)}
                    id={"version-#{row.dom}-page"}
                    class="btn btn-sm btn-soft"
                  >
                    Full details <.icon name="hero-arrow-right-mini" class="size-4" />
                  </.link>
                  <.want_button
                    :if={@can_search and row.owned == []}
                    id={"want-version-#{row.dom}"}
                    item={@entry.item}
                    edition={row.skip}
                    edition_title={version_line(row.version)}
                    wanted={
                      Cantella.Acquisition.Wanting.entry_wanted(@wanted, @entry, elem(row.skip, 1))
                    }
                    class="btn-sm"
                  />
                  <.link
                    :if={@can_search and row.owned == []}
                    id={"search-version-#{row.dom}"}
                    navigate={search_path(@artist, @entry.item, row.skip, version_line(row.version))}
                    class="btn btn-sm btn-ghost"
                  >
                    Manual search
                  </.link>
                  <button
                    :if={row.owned == []}
                    phx-click="discogs-not-interested"
                    phx-value-type={elem(row.skip, 0)}
                    phx-value-id={elem(row.skip, 1)}
                    phx-value-skip={to_string(!row.not_interested)}
                    class="btn btn-sm btn-ghost"
                  >
                    {if row.not_interested, do: "Undo", else: "Not interested"}
                  </button>
                  <a
                    href={row.url}
                    target="_blank"
                    rel="noopener"
                    class="btn btn-sm btn-ghost ml-auto"
                  >
                    Open on {row.sources |> List.first() |> Cantella.Editions.source_name()}
                    <.icon name="hero-arrow-up-right-mini" class="size-3.5" />
                  </a>
                </div>
              </div>
            </details>
          </li>
        </ul>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :item, :map, required: true
  attr :wanted, :any, default: nil
  attr :edition, :any, default: nil
  attr :edition_title, :string, default: nil
  attr :class, :string, default: nil

  # Wanting a Discography entry or one edition (#121), or no longer.
  def want_button(assigns) do
    ~H"""
    <button
      :if={@wanted}
      id={@id}
      phx-click="acq-unwant"
      phx-value-wanted={@wanted.id}
      data-wanted
      class={["btn btn-xs btn-soft btn-primary", @class]}
      title={@wanted.last_result || "Searching"}
    >
      <.icon name="hero-star-solid" class="size-3" /> Wanted
    </button>
    <button
      :if={!@wanted}
      id={@id}
      phx-click="acq-want"
      phx-value-type={@item.item_type}
      phx-value-id={@item.discogs_id}
      phx-value-title={@item.title}
      phx-value-year={@item.year}
      phx-value-edition_type={@edition && elem(@edition, 0)}
      phx-value-edition_id={@edition && elem(@edition, 1)}
      phx-value-edition_title={@edition_title}
      class={["btn btn-xs btn-ghost", @class]}
      title="Download it: Cantella searches now and keeps looking"
    >
      <.icon name="hero-star" class="size-3" /> Want
    </button>
    """
  end

  # Manual search for a Discography entry, or one edition of it.
  @doc "Manual search for an item, or one edition of it."
  def search_path(artist, item, edition \\ nil, edition_title \\ nil) do
    params =
      %{
        "artist" => artist.id,
        "source" => if(item.item_type == "release-group", do: "musicbrainz", else: "discogs"),
        "type" => item.item_type,
        "id" => item.discogs_id,
        "title" => item.title
      }
      |> Map.merge(
        case edition do
          {type, id} ->
            %{"edition_type" => type, "edition_id" => id, "edition_title" => edition_title}

          nil ->
            %{}
        end
      )

    ~p"/downloads/search?#{params}"
  end

  defp version_formats(version) do
    case version.formats |> Enum.uniq() |> Enum.take(3) |> Enum.join(", ") do
      "" -> "Edition"
      formats -> formats
    end
  end

  defp version_label(version),
    do: [version.label, version.catno] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" ")

  defp version_line(version) do
    [
      version.year,
      version.formats |> Enum.uniq() |> Enum.take(3) |> Enum.join(", "),
      [version.label, version.catno] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" "),
      version.country
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end

  @doc "One item's kind, as Discover shows it: \"Album\", \"EP\"; nil when not sorted yet."
  def kind_name(:album), do: "Album"
  def kind_name(:ep), do: "EP"
  def kind_name(:single), do: "Single"
  def kind_name(:live), do: "Live"
  def kind_name(:compilation), do: "Compilation"
  def kind_name(:other), do: "Other"
  def kind_name(nil), do: nil

  defp kind_heading(:album), do: "Albums"
  defp kind_heading(:ep), do: "EPs"
  defp kind_heading(:single), do: "Singles"
  defp kind_heading(:live), do: "Live"
  defp kind_heading(:compilation), do: "Compilations"
  defp kind_heading(:other), do: "Other"
  defp kind_heading(nil), do: "Not sorted yet"

  # A version's own page, under its album's.
  defp version_page(artist, entry, row) do
    {source, id} =
      case row.dom do
        "mb-" <> mbid -> {"musicbrainz", mbid}
        discogs_id -> {"discogs", discogs_id}
      end

    ~p"/artists/#{artist.id}/albums/#{entry.item.item_type}/#{entry.item.discogs_id}/versions/#{source}/#{id}"
  end

  @doc "An item's page on Discogs or MusicBrainz."
  def item_url(%{item_type: "master", discogs_id: id}),
    do: "https://www.discogs.com/master/#{id}"

  def item_url(%{item_type: "release-group", discogs_id: id}),
    do: "https://musicbrainz.org/release-group/#{id}"

  def item_url(%{discogs_id: id}), do: "https://www.discogs.com/release/#{id}"

  defp origin(%{origin: :tags}), do: "From tags"
  defp origin(%{origin: :confirmed} = link), do: "Confirmed by #{username(link)}"
  defp origin(%{origin: :added} = link), do: "Added by #{username(link)}"
  defp origin(%{origin: :matched}), do: "Matched from your Edition details"
  defp origin(%{origin: :crossed}), do: "Linked through MusicBrainz"

  defp username(%{user: %{username: username}}), do: username
  defp username(_link), do: "a former User"

  @doc "Handles the Discogs events these components send, for any page."
  def handle_discogs_event("discogs-unlink", %{"id" => id}, scope),
    do: result(Discogs.unlink(scope, id), "Unlinked from Discogs.")

  def handle_discogs_event("discogs-resolve", %{"id" => id, "choice" => "use"}, scope),
    do: result(Discogs.resolve(scope, id, :use), "Now linked as your tags say.")

  def handle_discogs_event("discogs-resolve", %{"id" => id, "choice" => "keep"}, scope),
    do: result(Discogs.resolve(scope, id, :keep), "Kept the current link.")

  def handle_discogs_event("discogs-confirm", %{"id" => id}, scope),
    do: result(Discogs.confirm(scope, id), "Linked to Discogs.")

  def handle_discogs_event("discogs-dismiss", %{"artist" => id}, scope),
    do: result(Discogs.dismiss(scope, id), "None of these, then. They won't be suggested again.")

  def handle_discogs_event("discogs-search", %{"artist" => id, "query" => query}, scope),
    do: result(Discogs.search_again(scope, id, query), "Searching Discogs.")

  def handle_discogs_event("discogs-add", %{"artist" => id, "url" => url}, scope),
    do: result(Discogs.add_artist_link(scope, id, url), "Linked to Discogs.")

  def handle_discogs_event(
        "discogs-completionist",
        %{"level" => level, "subject" => subject, "choice" => value},
        scope
      )
      when level in ["artist", "master"] and value in ["on", "off", "inherit"] do
    result(
      Completionist.set(
        scope,
        String.to_existing_atom(level),
        subject,
        String.to_existing_atom(value)
      ),
      "Saved for you."
    )
  end

  def handle_discogs_event("discogs-refresh", %{"artist" => id}, scope),
    do: result(Checklist.refresh_now(scope, id), "Refreshing.")

  def handle_discogs_event("discogs-match", %{"release" => id, "item" => item}, scope) do
    case String.split(item, ":", parts: 2) do
      [type, discogs_id] when type in ["master", "release", "release-group"] ->
        result(Checklist.match(scope, id, {type, discogs_id}), "Matched.")

      _ ->
        {:error, "Choose what it matches first."}
    end
  end

  def handle_discogs_event("discogs-not-on-discogs", %{"release" => id}, scope),
    do: result(Checklist.match(scope, id, nil), "Noted: not on Discogs.")

  def handle_discogs_event(
        "discogs-not-interested",
        %{"type" => type, "id" => id, "skip" => skip},
        scope
      )
      when type in ["master", "release", "release-group", "mb-release"],
      do:
        result(
          Checklist.not_interested(scope, {type, id}, skip == "true"),
          if(skip == "true", do: "Not interested. It won't count.", else: "Counted again.")
        )

  defp result(:ok, message), do: {:info, message}
  defp result({:ok, _}, message), do: {:info, message}
  defp result({:error, :unauthorized}, _), do: {:error, "You can't change Discogs links."}
  defp result({:error, message}, _) when is_binary(message), do: {:error, message}
  defp result({:error, _}, _), do: {:error, "That didn't work. Try again."}
end
