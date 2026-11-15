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

  defp result(:ok, message), do: {:info, message}
  defp result({:ok, _}, message), do: {:info, message}
  defp result({:error, :unauthorized}, _), do: {:error, "You can't change Discogs links."}
  defp result({:error, message}, _) when is_binary(message), do: {:error, message}
  defp result({:error, _}, _), do: {:error, "That link has changed. Try again."}
end
