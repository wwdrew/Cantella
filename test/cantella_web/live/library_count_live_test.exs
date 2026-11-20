defmodule CantellaWeb.LibraryCountLiveTest do
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Cantella.{Catalogue, Repo}
  alias Cantella.Catalogue.Release
  alias Cantella.Library.{AudioFile, StorageRoot}

  setup :log_in_viewer

  setup do
    root =
      Repo.insert!(%StorageRoot{
        name: "Music #{System.unique_integer([:positive])}",
        path: "/music/#{System.unique_integer([:positive])}"
      })

    Repo.insert!(%AudioFile{
      storage_root_id: root.id,
      relative_path: "Low/01.flac",
      format: :flac,
      size: 1,
      mtime: DateTime.utc_now(:second),
      last_seen_at: DateTime.utc_now(),
      inspected_at: DateTime.utc_now(:second),
      duration_ms: 185_000,
      tags: %{
        "ARTIST" => ["David Bowie"],
        "ALBUM" => ["Low"],
        "TITLE" => ["Speed of Life"],
        "TRACKNUMBER" => ["1"]
      }
    })

    :ok = Catalogue.perform_cataloguing(root.id)
    :ok
  end

  test "albums count reflects Releases held", %{conn: conn} do
    {:ok, view, _html} =
      live_isolated(conn, CantellaWeb.LibraryCountLive, session: %{"kind" => "albums"})

    assert has_element?(view, "#nav-count-albums")
    assert Repo.aggregate(Release, :count) >= 1
    assert render(view) =~ ~s(data-value="#{Repo.aggregate(Release, :count)}")
  end

  test "a catalogue job turns the building pulse on", %{conn: conn} do
    {:ok, view, _html} =
      live_isolated(conn, CantellaWeb.LibraryCountLive, session: %{"kind" => "artists"})

    Oban.insert!(
      Cantella.Catalogue.CatalogueWorker.new(%{storage_root_id: Ecto.UUID.generate()},
        meta: %{label: "Updating the catalogue · Test"}
      )
    )

    send(view.pid, :recount)
    html = render(view)
    assert html =~ ~s(data-building="true")
    assert has_element?(view, ".nav-count-orb")
  end
end
