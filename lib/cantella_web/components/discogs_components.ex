defmodule CantellaWeb.DiscogsComponents do
  @moduledoc "External Links to Discogs, as artist and release pages show them."
  use CantellaWeb, :html

  import CantellaWeb.CatalogueComponents, only: [cover_grid: 1, release_card: 1, media_icons: 1]

  alias Cantella.Discogs
  alias Cantella.Discogs.{Checklist, Collection, Completionist}
  alias CantellaWeb.Format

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

  attr :id, :string, required: true
  attr :artist, :any, required: true
  attr :release_count, :integer, required: true
  attr :search, :any, required: true
  attr :title, :boolean, default: true, doc: "ask which Discogs artist this is"
  attr :collapse_tools, :boolean, default: false, doc: "fold Search again and paste away"

  @doc "An Artist's Candidates to choose from, with Search again and paste a link."
  def candidate_picker(assigns) do
    ~H"""
    <section id={@id} class="space-y-3 panel">
      <h2 :if={@title} class="text-sm font-semibold">Which {@artist.name} is this on Discogs?</h2>
      <h2 :if={!@title} class="font-semibold">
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
              <p :if={candidate.profile} class="line-clamp-2 text-xs text-muted">
                {candidate.profile}
              </p>
            </div>
            <button phx-click="discogs-confirm" phx-value-id={candidate.id} class="btn btn-sm">
              This one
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
        None of these
      </button>

      <details open={!@collapse_tools} class="group">
        <summary
          :if={@collapse_tools}
          class="cursor-pointer text-xs text-muted hover:text-base-content"
        >
          Search again or paste a link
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
            <input
              name="url"
              placeholder="https://www.discogs.com/artist/…"
              class="input input-sm join-item"
              aria-label="Discogs artist link"
            />
            <button class="btn btn-sm join-item">Link</button>
          </form>
        </div>
      </details>
    </section>
    """
  end

  attr :checklist, :map, required: true
  attr :artist, :any, required: true
  attr :can_edit, :boolean, default: false
  attr :can_search, :boolean, default: false, doc: "offer Manual search on what's missing (#119)"
  attr :wanted, :map, default: %{}, doc: "Wanted entries by `{type, id, edition_id}` (#121)"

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
        <.completionist_select
          id="completionist-artist"
          level="artist"
          subject={@artist.id}
          value={@checklist.completionist}
          label="Every edition"
        />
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
      </div>

      <section :for={{kind, entries} <- @checklist.sections} id={"discography-#{kind || "unsorted"}"}>
        <h2 class="mb-3 font-semibold">{kind_heading(kind)}</h2>
        <.cover_grid id={"discography-#{kind || "unsorted"}-items"}>
          <%= for entry <- entries do %>
            <div
              :if={entry.owned != []}
              id={"item-#{entry.item.item_type}-#{entry.item.discogs_id}"}
              data-owned
            >
              <div class="relative">
                <.release_card release={hd(entry.owned)} show_artist={false} />
                <.media_icons media={collected_media(entry)} class="absolute top-1.5 left-1.5" />
              </div>
              <.your_discogs entry={entry} />
              <.album_completionist
                :if={entry.item.item_type in ["master", "release-group"]}
                entry={entry}
              />
            </div>
            <div
              :if={entry.owned == []}
              id={"item-#{entry.item.item_type}-#{entry.item.discogs_id}"}
              data-missing
              data-collected={Cantella.Discogs.Checklist.collected?(entry)}
              class={["min-w-0", entry.not_interested && "opacity-40"]}
            >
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
                <div class="relative aspect-square overflow-hidden rounded-box bg-base-200">
                  <%!-- On your shelf: in colour, marked with how you own it. --%>
                  <.media_icons
                    media={collected_media(entry)}
                    class="absolute top-1.5 left-1.5 z-10"
                  />
                  <img
                    :if={entry.item.thumb}
                    src={entry.item.thumb}
                    alt={entry.item.title}
                    referrerpolicy="no-referrer"
                    class={[
                      "size-full object-cover",
                      !Cantella.Discogs.Checklist.collected?(entry) && "opacity-40 grayscale"
                    ]}
                  />
                  <div
                    :if={!entry.item.thumb}
                    class="flex size-full items-center justify-center text-base-content/30"
                  >
                    <.icon name="hero-musical-note" class="size-10" />
                  </div>
                </div>
                <p class="mt-2 truncate text-sm text-subtle group-hover:underline">
                  {entry.item.title}
                </p>
              </.link>
              <p class="flex items-center gap-1 text-xs text-faint">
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
                <button
                  phx-click="discogs-not-interested"
                  phx-value-type={entry.item.item_type}
                  phx-value-id={entry.item.discogs_id}
                  phx-value-skip={to_string(!entry.not_interested)}
                  class="link ml-auto"
                >
                  {if entry.not_interested, do: "Undo", else: "Not interested"}
                </button>
              </p>
              <div :if={@can_search} class="mt-1 flex flex-wrap gap-1">
                <.want_button
                  id={"want-#{entry.item.item_type}-#{entry.item.discogs_id}"}
                  item={entry.item}
                  wanted={Cantella.Acquisition.Wanting.entry_wanted(@wanted, entry)}
                />
                <.link
                  id={"search-#{entry.item.item_type}-#{entry.item.discogs_id}"}
                  navigate={search_path(@artist, entry.item)}
                  class="btn btn-xs btn-ghost"
                >
                  <.icon name="hero-magnifying-glass" class="size-3" /> Manual search
                </.link>
              </div>
              <.your_discogs entry={entry} />
              <.album_completionist
                :if={entry.item.item_type in ["master", "release-group"]}
                entry={entry}
              />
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

  attr :id, :string, required: true
  attr :level, :string, required: true
  attr :subject, :string, required: true
  attr :value, :atom, required: true
  attr :label, :string, required: true

  # On, Off or Inherit for this User, at an Artist or a Master.
  defp completionist_select(assigns) do
    ~H"""
    <form id={@id} phx-change="discogs-completionist" class="flex items-center gap-1 text-xs">
      <input type="hidden" name="level" value={@level} />
      <input type="hidden" name="subject" value={@subject} />
      <label for={"#{@id}-value"} class="text-muted">{@label}</label>
      <select id={"#{@id}-value"} name="value" class="select select-xs">
        <option value="inherit" selected={@value == :inherit}>Inherit</option>
        <option value="on" selected={@value == :on}>On</option>
        <option value="off" selected={@value == :off}>Off</option>
      </select>
    </form>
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

  # The User's own Discogs collection and wantlist items of the album (#26).
  def your_discogs(assigns) do
    lists = Map.get(assigns.entry, :discogs_lists, %{collection: [], wantlist: []})

    assigns =
      assign(assigns,
        id: "item-#{assigns.entry.item.item_type}-#{assigns.entry.item.discogs_id}",
        media: lists.collection |> Enum.flat_map(&Collection.media/1) |> Enum.uniq(),
        in_collection: lists.collection != [],
        wanted: lists.wantlist != []
      )

    ~H"""
    <p :if={@in_collection or @wanted} class="mt-1 flex flex-wrap gap-1">
      <.link
        :if={@in_collection}
        id={"#{@id}-collection"}
        navigate={~p"/your-discogs"}
        class="badge badge-success badge-soft badge-xs"
      >
        In your collection{if @media != [], do: ": #{Enum.join(@media, ", ")}"}
      </.link>
      <.link
        :if={@wanted}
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

  def album_completionist(assigns) do
    ~H"""
    <.completionist_select
      id={"completionist-master-#{@entry.item.discogs_id}"}
      level="master"
      subject={@entry.item.discogs_id}
      value={@entry.completionist}
      label="Every edition"
    />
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
      <details :if={@entry.versions} open class="rounded-box border border-base-300 px-3 py-2">
        <summary class="cursor-pointer">
          <span id={"edition-score-#{@entry.item.discogs_id}"} class="font-semibold">
            {@entry.edition_score.owned} of {@entry.edition_score.total} editions
          </span>
          of {@entry.item.title}
        </summary>
        <p
          :for={release <- Map.get(@entry, :uncatalogued, [])}
          id={"uncatalogued-#{release.id}"}
          class="mt-1 text-subtle"
        >
          <.link navigate={~p"/releases/#{release.id}"} class="link">{release.title}</.link>
          is yours too: {Cantella.Catalogue.Uncatalogued.label(release.uncatalogued_kind)
          |> String.downcase()}, not counted as an edition.
        </p>
        <p
          :for={release <- @entry.unsure}
          id={"unsure-#{release.id}"}
          class="mt-1 text-warning"
        >
          <.link navigate={~p"/releases/#{release.id}"} class="link">{release.title}</.link>
          is yours, but which version? Find your edition on its page.
        </p>
        <ul class="mt-1 divide-y divide-base-300">
          <li
            :for={row <- @entry.versions}
            id={"version-#{row.dom}"}
            data-owned={row.owned != []}
            class={[
              "flex flex-wrap items-center gap-2 py-1",
              row.owned == [] && "text-muted",
              row.not_interested && row.owned == [] && "opacity-40"
            ]}
          >
            <.icon
              name={if row.owned != [], do: "hero-check-circle", else: "hero-minus-circle"}
              class={["size-4", row.owned != [] && "text-success"]}
            />
            <.link
              navigate={version_page(@artist, @entry, row)}
              id={"version-#{row.dom}-page"}
              class="hover:underline"
            >
              {version_line(row.version)}
            </.link>
            <a
              href={row.url}
              target="_blank"
              rel="noopener"
              class="text-faint hover:text-base-content"
              title="Open on its source's site"
              aria-label="Open on its source's site"
            >
              <.icon name="hero-arrow-up-right-mini" class="size-3.5" />
            </a>
            <span :if={row.only} id={"version-#{row.dom}-only"} class="badge badge-ghost badge-xs">
              {Cantella.Editions.source_name(row.only)} only
            </span>
            <.link
              :for={release <- row.owned}
              navigate={~p"/releases/#{release.id}"}
              class="link"
            >
              yours
            </.link>
            <span :if={row.not_interested and row.owned == []}>· Not interested</span>
            <.want_button
              :if={@can_search and row.owned == []}
              id={"want-version-#{row.dom}"}
              item={@entry.item}
              edition={row.skip}
              edition_title={version_line(row.version)}
              wanted={Cantella.Acquisition.Wanting.entry_wanted(@wanted, @entry, elem(row.skip, 1))}
              class="ml-auto"
            />
            <.link
              :if={@can_search and row.owned == []}
              id={"search-version-#{row.dom}"}
              navigate={search_path(@artist, @entry.item, row.skip, version_line(row.version))}
              class="link"
            >
              Manual search
            </.link>
            <button
              :if={row.owned == []}
              phx-click="discogs-not-interested"
              phx-value-type={elem(row.skip, 0)}
              phx-value-id={elem(row.skip, 1)}
              phx-value-skip={to_string(!row.not_interested)}
              class={["link", !@can_search && "ml-auto"]}
            >
              {if row.not_interested, do: "Undo", else: "Not interested"}
            </button>
          </li>
        </ul>
      </details>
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
        %{"level" => level, "subject" => subject, "value" => value},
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
