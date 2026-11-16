defmodule SongOrbitWeb.MusicBrainzComponents do
  @moduledoc "External Links to MusicBrainz, as release pages show them."
  use SongOrbitWeb, :html

  alias SongOrbit.MusicBrainz

  attr :link, :any, required: true, doc: "the linked ExternalLink"
  attr :can_edit, :boolean, default: false

  def musicbrainz_link(assigns) do
    ~H"""
    <div id="musicbrainz-link" class="flex flex-wrap items-center gap-x-3 gap-y-1 text-sm">
      <a href={MusicBrainz.url(@link)} target="_blank" rel="noopener" class="link font-medium">
        <.icon name="hero-arrow-top-right-on-square" class="size-4" />
        {@link.name || "MusicBrainz #{@link.subject_type}"} on MusicBrainz
      </a>
      <span id="musicbrainz-link-origin" class="text-xs text-base-content/60">{origin(@link)}</span>
      <button
        :if={@can_edit}
        id="musicbrainz-unlink"
        phx-click="musicbrainz-unlink"
        phx-value-id={@link.id}
        data-confirm="Unlink this from MusicBrainz? SongOrbit won't link it again by itself."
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
        Your tags say this is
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
          Use the tags' link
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
end
