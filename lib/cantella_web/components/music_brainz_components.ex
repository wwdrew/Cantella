defmodule CantellaWeb.MusicBrainzComponents do
  @moduledoc "External Links to MusicBrainz, as release pages show them."
  use CantellaWeb, :html

  alias Cantella.MusicBrainz

  attr :link, :any, required: true, doc: "the linked ExternalLink"
  attr :can_edit, :boolean, default: false
  attr :ask, :boolean, default: false, doc: "ask on the page first, which tags go too"

  def musicbrainz_link(assigns) do
    ~H"""
    <div id="musicbrainz-link" class="flex flex-wrap items-center gap-x-3 gap-y-1 text-sm">
      <a href={MusicBrainz.url(@link)} target="_blank" rel="noopener" class="link font-medium">
        <.icon name="hero-arrow-top-right-on-square" class="size-4" />
        {@link.name || "MusicBrainz #{@link.subject_type}"} on MusicBrainz
      </a>
      <span id="musicbrainz-link-origin" class="text-xs text-muted">{origin(@link)}</span>
      <button
        :if={@can_edit}
        id="musicbrainz-unlink"
        phx-click={if @ask, do: "unlink-ask", else: "musicbrainz-unlink"}
        phx-value-id={@link.id}
        data-confirm={
          if !@ask, do: "Unlink this from MusicBrainz? Cantella won't link it again by itself."
        }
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

  def musicbrainz_conflict(assigns) do
    ~H"""
    <div id="musicbrainz-conflict" class="alert alert-warning text-sm">
      <.icon name="hero-exclamation-triangle" class="size-5" />
      <div class="flex-1">
        {if @conflict.origin == :disc_id,
          do: "The disc in your rip log is",
          else: "Your tags say this is"}
        <a href={MusicBrainz.url(@conflict)} target="_blank" rel="noopener" class="link">
          {@conflict.name || @conflict.external_id}
        </a>
        on MusicBrainz, but it's linked to <a
          :if={@current}
          href={MusicBrainz.url(@current)}
          target="_blank"
          rel="noopener"
          class="link"
        >
          {@current.name || @current.external_id}
        </a>.
      </div>
      <div :if={@can_edit} class="flex gap-2">
        <button
          id="musicbrainz-use-tags"
          phx-click="musicbrainz-resolve"
          phx-value-id={@conflict.id}
          phx-value-choice="use"
          class="btn btn-sm"
        >
          {if @conflict.origin == :disc_id, do: "Use the rip log's", else: "Use the tags' link"}
        </button>
        <button
          id="musicbrainz-keep"
          phx-click="musicbrainz-resolve"
          phx-value-id={@conflict.id}
          phx-value-choice="keep"
          class="btn btn-sm btn-ghost"
        >
          Keep the current one
        </button>
      </div>
    </div>
    """
  end

  defp origin(%{origin: :tags}), do: "From tags"
  defp origin(%{origin: :confirmed} = link), do: "Confirmed by #{username(link)}"
  defp origin(%{origin: :added} = link), do: "Added by #{username(link)}"
  defp origin(%{origin: :matched}), do: "Matched from your Edition details"
  defp origin(%{origin: :crossed}), do: "Linked through Discogs"
  defp origin(%{origin: :disc_id}), do: "Matched from your rip log's disc"
  defp origin(_link), do: nil

  defp username(%{user: %{username: username}}), do: username
  defp username(_link), do: "a former User"

  @doc "Handles the MusicBrainz events these components send, for any page."
  def handle_musicbrainz_event("musicbrainz-unlink", %{"id" => id}, scope),
    do: result(MusicBrainz.unlink(scope, id), "Unlinked from MusicBrainz.")

  def handle_musicbrainz_event("musicbrainz-resolve", %{"id" => id, "choice" => "use"}, scope),
    do: result(MusicBrainz.resolve(scope, id, :use), "Now linked as your tags say.")

  def handle_musicbrainz_event("musicbrainz-resolve", %{"id" => id, "choice" => "keep"}, scope),
    do: result(MusicBrainz.resolve(scope, id, :keep), "Kept the current link.")

  defp result(:ok, message), do: {:info, message}
  defp result({:error, :unauthorized}, _), do: {:error, "You can't change MusicBrainz links."}
  defp result(_, _), do: {:error, "That didn't work. Try again."}

  attr :unlinking, :map, required: true, doc: "%{link, rows: [%{field, label, value, files}]}"

  @doc "What unlinking an edition does, said first: the album stays, the edition's tags go."
  def unlink_ask(assigns) do
    ~H"""
    <form
      id="unlink-ask"
      phx-submit="unlink-do"
      class="space-y-2 rounded-lg border border-warning/60 bg-warning/10 p-3 text-sm"
    >
      <h3 class="font-semibold">Unlink “{@unlinking.link.name}” from MusicBrainz?</h3>
      <p>
        Cantella will forget this edition and never pick it again. If MusicBrainz says which
        album it belongs to, the album stays linked, so you keep the album-level details.
      </p>
      <div :if={@unlinking.rows != []} class="space-y-1">
        <p>
          These tags in your files belong to an edition, not to the album. Ticked ones will be
          <strong>removed from the files</strong>
          when you press the button:
        </p>
        <label :for={row <- @unlinking.rows} class="flex items-center gap-2">
          <input
            type="checkbox"
            name="fields[]"
            value={row.field}
            checked
            class="checkbox checkbox-sm"
          />
          <span>
            {row.label}: <strong>{row.value}</strong>
            <span class="text-muted">({ngettext("1 file", "%{count} files", row.files)})</span>
          </span>
        </label>
      </div>
      <p :if={@unlinking.rows == []} class="text-muted">
        None of your files carry edition tags, so no files will change.
      </p>
      <div class="flex gap-2">
        <button id="unlink-do" class="btn btn-sm btn-primary">
          {if @unlinking.rows == [], do: "Unlink", else: "Unlink and remove the ticked tags"}
        </button>
        <button
          type="button"
          id="unlink-cancel"
          phx-click="unlink-cancel"
          class="btn btn-sm btn-ghost"
        >
          Keep it linked
        </button>
      </div>
    </form>
    """
  end

  attr :link, :any, required: true, doc: "the album's ExternalLink"
  attr :release_id, :string, required: true
  attr :can_edit, :boolean, default: false

  def musicbrainz_album_link(assigns) do
    ~H"""
    <div id="musicbrainz-album-link" class="space-y-1 text-sm">
      <div class="flex flex-wrap items-center gap-x-3 gap-y-1">
        <a
          href={MusicBrainz.Albums.url(@link)}
          target="_blank"
          rel="noopener"
          class="link font-medium"
        >
          <.icon name="hero-arrow-top-right-on-square" class="size-4" />
          {@link.name || "This album"} on MusicBrainz (the album)
        </a>
        <button
          :if={@can_edit}
          id="musicbrainz-album-unlink"
          phx-click="album-unlink"
          class="btn btn-xs btn-ghost"
        >
          Unlink
        </button>
        <.look_again :if={@can_edit} id="musicbrainz-album-look-again" release_id={@release_id} />
      </div>
      <p class="text-muted">
        Cantella knows which album this is, but not which edition (which pressing). So it only uses
        what's true of the album itself: title, artist, original date and type. If you find out
        the edition, pick it below.
      </p>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :release_id, :string, required: true
  attr :source, :string, default: "musicbrainz"

  @doc "Asks MusicBrainz again, as if for the first time. Nothing is linked or changed by it."
  def look_again(assigns) do
    ~H"""
    <button
      id={@id}
      phx-click="edition-search"
      phx-value-release={@release_id}
      phx-value-source={@source}
      class="btn btn-xs btn-ghost"
      title="Asks again. Nothing is linked until you choose."
    >
      <.icon name="hero-arrow-path" class="size-3.5" /> Look again
    </button>
    """
  end

  attr :choices, :list, required: true
  attr :release_id, :string, required: true
  attr :id, :string, default: "album-choice"

  def album_choice(assigns) do
    ~H"""
    <section id={@id} class="space-y-2 rounded-lg border border-base-300 p-3">
      <div class="flex flex-wrap items-center gap-3">
        <h3 class="font-semibold">
          {if length(@choices) == 1, do: "Is this the album?", else: "Which album is this?"}
        </h3>
        <.look_again id={"#{@id}-look-again"} release_id={@release_id} />
      </div>
      <p class="text-sm text-muted">
        {if length(@choices) == 1,
          do: "This is the likeliest album on MusicBrainz.",
          else: "These are the likeliest albums on MusicBrainz, best first."} Pick the one that's yours. You only need the exact edition (the pressing) if you know it, and you can set that afterwards.
      </p>
      <ul class="divide-y divide-base-300 text-sm">
        <li
          :for={choice <- @choices}
          id={"album-choice-#{choice.id}"}
          class="flex flex-wrap items-center gap-3 py-2"
        >
          <span class="min-w-0 flex-1">
            <a
              href={"https://musicbrainz.org/release-group/#{choice.id}"}
              target="_blank"
              rel="noopener"
              class="link font-medium"
            >
              {choice.facts["album"]}
            </a>
            <span class="text-muted">
              · {choice.facts["album_artist"]}
              <span :if={choice.facts["original_date"]}>· {choice.facts["original_date"]}</span>
              <span :if={choice.facts["release_type"]}>· {choice.facts["release_type"]}</span>
              · {ngettext("1 edition found", "%{count} editions found", choice.editions)}
            </span>
          </span>
          <button phx-click="album-choose" phx-value-id={choice.id} class="btn btn-sm btn-primary">
            This album
          </button>
        </li>
      </ul>
    </section>
    """
  end
end
