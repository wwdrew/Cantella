defmodule CantellaWeb.MetadataComponents do
  @moduledoc """
  The Metadata section's tabs (#169): the overview and each worklist, so
  they read as one place rather than ten pages.
  """
  use CantellaWeb, :html

  @tabs [
    overview: {"Overview", "/metadata"},
    suggestions: {"Suggestions", "/releases/suggestions"},
    fill: {"Fill gaps", "/metadata/fill"},
    discogs: {"Discogs", "/releases/discogs"},
    musicbrainz: {"MusicBrainz", "/releases/musicbrainz"},
    matches: {"Matches", "/releases/matches"},
    artists: {"Artists", "/artists/discogs"},
    duplicates: {"Duplicates", "/artists/duplicates"},
    recordings: {"Recordings", "/library/acoustid"},
    artwork: {"Artwork", "/releases/artwork"},
    replaygain: {"ReplayGain", "/releases/replaygain"},
    rename: {"Rename", "/releases/rename"},
    rips: {"Rips", "/releases/rips"}
  ]

  attr :current, :atom, required: true, values: Keyword.keys(@tabs)

  def metadata_tabs(assigns) do
    assigns = assign(assigns, :tabs, @tabs)

    ~H"""
    <nav
      id="metadata-tabs"
      aria-label="Metadata"
      role="tablist"
      class="tabs tabs-border -mx-1 overflow-x-auto whitespace-nowrap px-1"
    >
      <.link
        :for={{key, {label, path}} <- @tabs}
        id={"metadata-tab-#{key}"}
        role="tab"
        navigate={path}
        aria-selected={to_string(key == @current)}
        class={["tab", key == @current && "tab-active"]}
      >
        {label}
      </.link>
    </nav>
    """
  end
end
