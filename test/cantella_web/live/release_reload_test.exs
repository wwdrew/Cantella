defmodule CantellaWeb.ReleaseReloadTest do
  # Changes the reload window app-wide, so not async.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.ExternalLink
  alias Cantella.Repo

  setup :log_in_editor

  setup do
    previous = Application.get_env(:cantella, :release_page_reload_ms)
    Application.put_env(:cantella, :release_page_reload_ms, 50)
    on_exit(fn -> Application.put_env(:cantella, :release_page_reload_ms, previous) end)

    shining = Repo.insert!(%Artist{name: "Shining", name_key: "shining"})

    release =
      Repo.insert!(%Release{title: "Blackjazz", grouping_key: "blackjazz", artist_id: shining.id})

    %{release: release}
  end

  test "a burst of library-wide changes reloads the page once, after the window", %{
    conn: conn,
    release: release
  } do
    {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}?tab=sources")
    refute has_element?(view, "#discogs-link")

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "discogs",
      external_id: "2131338",
      name: "Shining – Blackjazz",
      status: :linked,
      origin: :tags
    })

    for _ <- 1..20, do: send(view.pid, {:discogs, :changed})

    # Still within the window: nothing reloaded yet.
    refute has_element?(view, "#discogs-link")

    Process.sleep(100)
    assert has_element?(view, "#discogs-link")
  end
end
