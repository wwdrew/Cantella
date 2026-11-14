defmodule SongOrbitWeb.CatalogueComponents do
  @moduledoc "Covers, release cards and other pieces shared by the catalogue pages."
  use SongOrbitWeb, :html

  attr :hash, :string, default: nil, doc: "the Release's artwork hash"
  attr :alt, :string, required: true
  attr :class, :string, default: nil

  def cover(assigns) do
    ~H"""
    <div class={["aspect-square overflow-hidden rounded-box bg-base-300", @class]}>
      <img
        :if={@hash}
        src={~p"/artwork/#{@hash}"}
        alt={@alt}
        loading="lazy"
        class="size-full object-cover"
      />
      <div :if={!@hash} class="grid size-full place-items-center text-base-content/30">
        <.icon name="hero-musical-note" class="size-1/3" />
      </div>
    </div>
    """
  end

  attr :release, :map, required: true
  attr :show_artist, :boolean, default: true

  def release_card(assigns) do
    ~H"""
    <.link navigate={~p"/releases/#{@release.id}"} class="group block min-w-0">
      <.cover hash={@release.artwork_hash} alt={@release.title} />
      <p class="mt-2 truncate text-sm font-medium group-hover:underline">{@release.title}</p>
      <p class="truncate text-xs text-base-content/60">
        <span :if={@show_artist}>{artist_name(@release.artist)}</span>
        <span :if={@show_artist && @release.year}>·</span>
        <span :if={@release.year}>{@release.year}</span>
      </p>
    </.link>
    """
  end

  attr :id, :string, required: true
  slot :inner_block, required: true

  def cover_grid(assigns) do
    ~H"""
    <div id={@id} class="grid grid-cols-2 gap-4 sm:grid-cols-3 md:grid-cols-4 xl:grid-cols-6">
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :page, :integer, required: true
  attr :total_pages, :integer, required: true
  attr :path, :any, required: true, doc: "fn page -> path"

  def pagination(assigns) do
    ~H"""
    <nav :if={@total_pages > 1} id="pagination" class="flex items-center justify-between text-sm">
      <.link :if={@page > 1} id="prev-page" patch={@path.(@page - 1)} class="btn btn-sm">
        Previous
      </.link>
      <span class="mx-auto text-base-content/70">Page {@page} of {@total_pages}</span>
      <.link :if={@page < @total_pages} id="next-page" patch={@path.(@page + 1)} class="btn btn-sm">
        Next
      </.link>
    </nav>
    """
  end

  def artist_name(nil), do: "Unknown artist"
  def artist_name(artist), do: artist.name

  @doc "The `page` query param as a positive integer."
  def page_param(params) do
    case Integer.parse(params["page"] || "1") do
      {n, ""} when n > 0 -> n
      _ -> 1
    end
  end
end
