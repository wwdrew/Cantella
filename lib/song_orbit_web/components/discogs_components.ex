defmodule SongOrbitWeb.DiscogsComponents do
  @moduledoc "External Links to Discogs, as artist and release pages show them."
  use SongOrbitWeb, :html

  alias SongOrbit.Discogs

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

  defp origin(%{origin: :tags}), do: "From tags"
  defp origin(%{origin: :confirmed} = link), do: "Confirmed by #{username(link)}"
  defp origin(%{origin: :added} = link), do: "Added by #{username(link)}"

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

  defp result(:ok, message), do: {:info, message}
  defp result({:ok, _}, message), do: {:info, message}
  defp result({:error, :unauthorized}, _), do: {:error, "You can't change Discogs links."}
  defp result({:error, message}, _) when is_binary(message), do: {:error, message}
  defp result({:error, _}, _), do: {:error, "That didn't work. Try again."}
end
