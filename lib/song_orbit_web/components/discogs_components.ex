defmodule SongOrbitWeb.DiscogsComponents do
  @moduledoc "External Links to Discogs, as artist and release pages show them."
  use SongOrbitWeb, :html

  import SongOrbitWeb.CatalogueComponents, only: [cover_grid: 1, release_card: 1]

  alias SongOrbit.Discogs
  alias SongOrbit.Discogs.{Checklist, Completionist, Editions}
  alias SongOrbitWeb.Format

  attr :link, :any, required: true, doc: "the linked ExternalLink"
  attr :can_edit, :boolean, default: false

  def discogs_link(assigns) do
    ~H"""
    <div id="discogs-link" class="flex flex-wrap items-center gap-x-3 gap-y-1 text-sm">
      <a href={Discogs.url(@link)} target="_blank" rel="noopener" class="link font-medium">
        <.icon name="hero-arrow-top-right-on-square" class="size-4" />
        {@link.name || "Discogs #{@link.subject_type} #{@link.external_id}"} on Discogs
      </a>
      <span id="discogs-link-origin" class="text-xs text-base-content/60">{origin(@link)}</span>
      <button
        :if={@can_edit}
        id="discogs-unlink"
        phx-click="discogs-unlink"
        phx-value-id={@link.id}
        data-confirm="Unlink this from Discogs? SongOrbit won't link it again by itself."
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
    <section id={@id} class="space-y-3 rounded-box border border-base-300 p-4">
      <h2 :if={@title} class="text-sm font-semibold">Which {@artist.name} is this on Discogs?</h2>
      <h2 :if={!@title} class="font-semibold">
        <.link navigate={~p"/artists/#{@artist.id}"} class="hover:underline">{@artist.name}</.link>
        <span class="text-xs font-normal text-base-content/60">
          · {ngettext("1 Release", "%{count} Releases", @release_count)}
        </span>
      </h2>

      <p
        :if={is_nil(@search) or is_nil(@search.searched_at)}
        id={"#{@id}-searching"}
        class="text-sm text-base-content/60"
      >
        <span class="loading loading-spinner loading-xs" /> Looking on Discogs…
      </p>

      <%= if @search && @search.searched_at do %>
        <p
          :if={@search.candidates == [] or @search.dismissed_at}
          id={"#{@id}-none"}
          class="text-sm text-base-content/60"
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
                <span class="text-xs text-base-content/70">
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
              <p :if={candidate.profile} class="line-clamp-2 text-xs text-base-content/60">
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
          class="cursor-pointer text-xs text-base-content/60 hover:text-base-content"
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

  attr :id, :string, required: true
  attr :release, :any, required: true
  attr :search, :any, required: true, doc: "the Release's EditionSearch, or nil"
  attr :title, :boolean, default: true, doc: "ask which edition this is"

  @doc """
  A Release's edition Candidates, each with the Edition details it agrees
  and disagrees with, plus None of these, Search again and paste a link.
  """
  def edition_picker(assigns) do
    ~H"""
    <section id={@id} class="space-y-3 rounded-box border border-base-300 p-4">
      <h2 :if={@title} class="text-sm font-semibold">Which edition is this on Discogs?</h2>
      <h2 :if={!@title} class="font-semibold">
        <.link navigate={~p"/releases/#{@release.id}"} class="hover:underline">
          {@release.title}
        </.link>
        <span class="text-xs font-normal text-base-content/60">
          · {(@release.artist && @release.artist.name) || "Unknown artist"} · {SongOrbitWeb.CatalogueComponents.edition_line(
            @release
          )}
        </span>
      </h2>

      <p
        :if={@search && is_nil(@search.searched_at)}
        id={"#{@id}-searching"}
        class="text-sm text-base-content/60"
      >
        <span class="loading loading-spinner loading-xs" /> Looking on Discogs…
      </p>

      <p
        :if={@search && @search.searched_at && (@search.candidates == [] or @search.dismissed_at)}
        id={"#{@id}-none"}
        class="text-sm text-base-content/60"
      >
        {if @search.dismissed_at,
          do: "None of the suggestions were right.",
          else: "Discogs found nothing for this edition."} Search again or paste a link.
      </p>

      <ul
        :if={@search && @search.searched_at && !@search.dismissed_at && @search.candidates != []}
        class="space-y-2"
      >
        <li
          :for={candidate <- @search.candidates}
          id={"edition-candidate-#{candidate.id}"}
          class="flex items-start gap-3"
        >
          <img
            :if={candidate.thumb}
            src={candidate.thumb}
            alt=""
            class="size-12 shrink-0 rounded object-cover"
            referrerpolicy="no-referrer"
          />
          <div :if={!candidate.thumb} class="size-12 shrink-0 rounded bg-base-200" />
          <div class="min-w-0 flex-1 text-sm">
            <p>
              <a href={Discogs.url(candidate)} target="_blank" rel="noopener" class="link font-medium">
                {candidate.title}
              </a>
              <span class="text-xs text-base-content/70">· {candidate_line(candidate)}</span>
            </p>
            <p class="flex flex-wrap gap-1 pt-0.5">
              <span
                :for={field <- candidate.agrees}
                class="badge badge-xs badge-success badge-outline"
                data-agrees={field}
              >
                {detail_label(field)} agrees
              </span>
              <span
                :for={field <- candidate.disagrees}
                class="badge badge-xs badge-warning badge-outline"
                data-disagrees={field}
              >
                {detail_label(field)} differs
              </span>
            </p>
            <p
              :if={candidate.rejection}
              id={"edition-candidate-#{candidate.id}-rejected"}
              class="text-xs text-warning"
            >
              {if candidate.rejection == :unlinked,
                do: "You unlinked this before.",
                else: "You chose None of these for this before."}
            </p>
          </div>
          <button phx-click="discogs-edition-choose" phx-value-id={candidate.id} class="btn btn-sm">
            This one
          </button>
        </li>
      </ul>

      <div class="flex flex-wrap gap-3">
        <button
          :if={@search && @search.searched_at && !@search.dismissed_at && @search.candidates != []}
          id={"#{@id}-dismiss"}
          phx-click="discogs-edition-dismiss"
          phx-value-release={@release.id}
          class="btn btn-sm btn-ghost"
        >
          None of these
        </button>
        <button
          id={"#{@id}-search"}
          phx-click="discogs-edition-search"
          phx-value-release={@release.id}
          class="btn btn-sm btn-ghost"
        >
          Search again
        </button>
        <form id={"#{@id}-add-form"} phx-submit="discogs-release-add" class="join">
          <input type="hidden" name="release" value={@release.id} />
          <input
            name="url"
            placeholder="https://www.discogs.com/release/…"
            class="input input-sm join-item"
            aria-label="Discogs release link"
          />
          <button class="btn btn-sm join-item">Link</button>
        </form>
      </div>
    </section>
    """
  end

  defp candidate_line(candidate) do
    label =
      [Enum.join(candidate.labels, ", "), Enum.join(candidate.catnos, ", ")]
      |> Enum.reject(&(&1 == ""))
      |> Enum.join(" ")

    [
      candidate.year,
      candidate.formats |> Enum.take(3) |> Enum.join(", "),
      label,
      candidate.country,
      candidate.tracks && ngettext("1 track", "%{count} tracks", candidate.tracks)
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end

  defp detail_label("barcode"), do: "Barcode"
  defp detail_label("catalog_number"), do: "Catalogue number"
  defp detail_label("label"), do: "Label"
  defp detail_label("country"), do: "Country"
  defp detail_label("year"), do: "Year"
  defp detail_label("media"), do: "Media"
  defp detail_label("tracks"), do: "Track count"

  attr :checklist, :map, required: true
  attr :artist, :any, required: true
  attr :can_edit, :boolean, default: false

  @doc "A linked Artist's Discography: owned items with your covers, missing ones dimmed."
  def discography(assigns) do
    ~H"""
    <section id="discography" class="space-y-6">
      <div class="flex flex-wrap items-center gap-x-3 gap-y-1 text-sm text-base-content/70">
        <span id="discography-score" class="font-semibold text-base-content">
          {@checklist.score.owned} of {@checklist.score.total}
        </span>
        <span>on Discogs</span>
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
          · <span class="loading loading-spinner loading-xs" /> fetching from Discogs…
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
              <.release_card release={hd(entry.owned)} show_artist={false} />
              <.album_completionist :if={entry.item.item_type == "master"} entry={entry} />
            </div>
            <div
              :if={entry.owned == []}
              id={"item-#{entry.item.item_type}-#{entry.item.discogs_id}"}
              data-missing
              class={["min-w-0", entry.not_interested && "opacity-40"]}
            >
              <a
                href={item_url(entry.item)}
                target="_blank"
                rel="noopener"
                class="group block"
                title="Not in your library. Open on Discogs."
              >
                <div class="aspect-square overflow-hidden rounded-box bg-base-200">
                  <img
                    :if={entry.item.thumb}
                    src={entry.item.thumb}
                    alt={entry.item.title}
                    referrerpolicy="no-referrer"
                    class="size-full object-cover opacity-40 grayscale"
                  />
                  <div
                    :if={!entry.item.thumb}
                    class="flex size-full items-center justify-center text-base-content/30"
                  >
                    <.icon name="hero-musical-note" class="size-10" />
                  </div>
                </div>
                <p class="mt-2 truncate text-sm text-base-content/70 group-hover:underline">
                  {entry.item.title}
                </p>
              </a>
              <p class="flex items-center gap-1 text-xs text-base-content/50">
                <span :if={entry.item.year}>{entry.item.year}</span>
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
              <.album_completionist :if={entry.item.item_type == "master"} entry={entry} />
            </div>
            <.editions :if={entry.tracked} entry={entry} />
          <% end %>
        </.cover_grid>
      </section>

      <section :if={@checklist.unmatched != []} id="discography-unmatched" class="space-y-2">
        <h2 class="font-semibold">Your Releases not matched</h2>
        <p class="text-xs text-base-content/60">
          These don't match exactly one item on Discogs by title.
        </p>
        <ul class="divide-y divide-base-300 rounded-box border border-base-300">
          <li
            :for={release <- @checklist.unmatched}
            id={"unmatched-#{release.id}"}
            class="flex flex-wrap items-center gap-3 px-4 py-2 text-sm"
          >
            <.link navigate={~p"/releases/#{release.id}"} class="flex-1 hover:underline">
              {release.title}
              <span :if={release.year} class="text-xs text-base-content/60">· {release.year}</span>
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
      <label for={"#{@id}-value"} class="text-base-content/60">{@label}</label>
      <select id={"#{@id}-value"} name="value" class="select select-xs">
        <option value="inherit" selected={@value == :inherit}>Inherit</option>
        <option value="on" selected={@value == :on}>On</option>
        <option value="off" selected={@value == :off}>Off</option>
      </select>
    </form>
    """
  end

  attr :entry, :map, required: true

  defp album_completionist(assigns) do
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

  # A tracked Master's versions: owned only through an exact link, the
  # rest missing.
  defp editions(assigns) do
    ~H"""
    <div
      id={"editions-#{@entry.item.discogs_id}"}
      class="col-span-2 space-y-1 text-xs sm:col-span-3 md:col-span-4 xl:col-span-6"
      data-tracked={@entry.tracked}
    >
      <p :if={@entry.tracked and is_nil(@entry.versions)} class="text-base-content/60">
        <span class="loading loading-spinner loading-xs" /> Fetching its versions from Discogs…
      </p>
      <details :if={@entry.versions} open class="rounded-box border border-base-300 px-3 py-2">
        <summary class="cursor-pointer">
          <span id={"edition-score-#{@entry.item.discogs_id}"} class="font-semibold">
            {@entry.edition_score.owned} of {@entry.edition_score.total} editions
          </span>
          of {@entry.item.title}
        </summary>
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
            id={"version-#{row.version.discogs_id}"}
            data-owned={row.owned != []}
            class={[
              "flex flex-wrap items-center gap-2 py-1",
              row.owned == [] && "text-base-content/60",
              row.not_interested && row.owned == [] && "opacity-40"
            ]}
          >
            <.icon
              name={if row.owned != [], do: "hero-check-circle", else: "hero-minus-circle"}
              class={["size-4", row.owned != [] && "text-success"]}
            />
            <a
              href={"https://www.discogs.com/release/#{row.version.discogs_id}"}
              target="_blank"
              rel="noopener"
              class="hover:underline"
            >
              {version_line(row.version)}
            </a>
            <.link
              :for={release <- row.owned}
              navigate={~p"/releases/#{release.id}"}
              class="link"
            >
              yours
            </.link>
            <span :if={row.not_interested and row.owned == []}>· Not interested</span>
            <button
              :if={row.owned == []}
              phx-click="discogs-not-interested"
              phx-value-type="release"
              phx-value-id={row.version.discogs_id}
              phx-value-skip={to_string(!row.not_interested)}
              class="link ml-auto"
            >
              {if row.not_interested, do: "Undo", else: "Not interested"}
            </button>
          </li>
        </ul>
      </details>
    </div>
    """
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

  defp kind_heading(:album), do: "Albums"
  defp kind_heading(:ep), do: "EPs"
  defp kind_heading(:single), do: "Singles"
  defp kind_heading(:live), do: "Live"
  defp kind_heading(:compilation), do: "Compilations"
  defp kind_heading(:other), do: "Other"
  defp kind_heading(nil), do: "Not sorted yet"

  defp item_url(%{item_type: "master", discogs_id: id}),
    do: "https://www.discogs.com/master/#{id}"

  defp item_url(%{discogs_id: id}), do: "https://www.discogs.com/release/#{id}"

  defp origin(%{origin: :tags}), do: "From tags"
  defp origin(%{origin: :confirmed} = link), do: "Confirmed by #{username(link)}"
  defp origin(%{origin: :added} = link), do: "Added by #{username(link)}"
  defp origin(%{origin: :matched}), do: "Matched from your Edition details"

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

  def handle_discogs_event("discogs-edition-choose", %{"id" => id}, scope),
    do: result(Editions.choose(scope, id), "Linked to Discogs.")

  def handle_discogs_event("discogs-edition-dismiss", %{"release" => id}, scope),
    do: result(Editions.dismiss(scope, id), "None of these, then. They won't be suggested again.")

  def handle_discogs_event("discogs-edition-search", %{"release" => id}, scope),
    do: result(Editions.search_again(scope, id), "Searching Discogs.")

  def handle_discogs_event("discogs-release-add", %{"release" => id, "url" => url}, scope),
    do: result(Discogs.add_release_link(scope, id, url), "Linked to Discogs.")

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
    do: result(Checklist.refresh_now(scope, id), "Refreshing from Discogs.")

  def handle_discogs_event("discogs-match", %{"release" => id, "item" => item}, scope) do
    case String.split(item, ":", parts: 2) do
      [type, discogs_id] when type in ["master", "release"] ->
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
      when type in ["master", "release"],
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
