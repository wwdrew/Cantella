defmodule CantellaWeb.MetadataTabsTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  setup :log_in_editor

  test "every Metadata page shows the tabs, with its own selected", %{conn: conn} do
    for {path, tab} <- [
          {"/metadata", "overview"},
          {"/metadata/fill", "fill"},
          {"/releases/suggestions", "suggestions"},
          {"/releases/discogs", "discogs"},
          {"/releases/musicbrainz", "musicbrainz"},
          {"/artists/discogs", "artists"},
          {"/library/acoustid", "recordings"},
          {"/releases/artwork", "artwork"},
          {"/releases/replaygain", "replaygain"},
          {"/releases/rename", "rename"},
          {"/releases/rips", "rips"}
        ] do
      {:ok, page, _html} = live(conn, path)
      assert has_element?(page, "#metadata-tab-#{tab}[aria-selected=true]"), path
      assert has_element?(page, "#metadata-tabs a[href='/metadata']"), path
    end
  end
end
