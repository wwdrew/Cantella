defmodule CantellaWeb.ArtistSplitLiveTest do
  # Writes settings or Storage Roots other tests also write: run alone, or the
  # unique indexes deadlock.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Cantella.{Catalogue, Repo}
  alias Cantella.Catalogue.Artist
  alias Cantella.Library.{AudioFile, StorageRoot}

  setup :log_in_editor

  setup do
    root =
      Repo.insert!(%StorageRoot{
        name: "Music #{System.unique_integer([:positive])}",
        path: "/music/#{System.unique_integer([:positive])}"
      })

    Repo.insert!(%AudioFile{
      storage_root_id: root.id,
      relative_path: "Spawn/01.flac",
      format: :flac,
      size: 1,
      mtime: DateTime.utc_now(:second),
      last_seen_at: DateTime.utc_now(),
      inspected_at: DateTime.utc_now(:second),
      duration_ms: 185_000,
      tags: %{
        "ARTIST" => ["Korn & The Dust Brothers"],
        "ALBUM" => ["Spawn The Album"],
        "COMPILATION" => ["1"],
        "TITLE" => ["Kick the P.A."],
        "TRACKNUMBER" => ["1"]
      }
    })

    :ok = Catalogue.perform_cataloguing(root.id)
    %{credit: Repo.get_by!(Artist, name: "Korn & The Dust Brothers")}
  end

  test "splits a credit by hand, shows its artists, and makes it one again", %{
    conn: conn,
    credit: credit
  } do
    {:ok, page, _html} = live(conn, ~p"/artists/#{credit.id}")
    assert has_element?(page, ~s(#split-artist[href="/artists/#{credit.id}/split"]))

    {:ok, form, _html} = live(conn, ~p"/artists/#{credit.id}/split")
    assert has_element?(form, "#split-name-0[value='Korn']")
    assert has_element?(form, "#split-name-1[value='The Dust Brothers']")

    {:ok, page, _html} =
      form
      |> form("#split-form", %{names: %{"0" => "Korn", "1" => "The Dust Brothers"}})
      |> render_submit()
      |> follow_redirect(conn, ~p"/artists/#{credit.id}")

    assert has_element?(page, "#artist-split", "split by hand")
    korn = Repo.get_by!(Artist, name: "Korn")
    assert has_element?(page, "#split-member-#{korn.id}", "Korn")

    {:ok, korn_page, _html} = live(conn, ~p"/artists/#{korn.id}")
    assert has_element?(korn_page, "#appears-on", "Spawn The Album")
    assert has_element?(korn_page, "#appears-on", "Kick the P.A.")
    assert has_element?(korn_page, "#appears-on", "Korn & The Dust Brothers")

    page |> element("#unsplit-artist") |> render_click()
    refute has_element?(page, "#artist-split")
  end

  test "each artist has a menu: rename inline opens on the preview", %{conn: conn, credit: credit} do
    {:ok, view, _html} = live(conn, ~p"/artists")
    assert has_element?(view, "#artist-menu-#{credit.id}")
    assert has_element?(view, ~s(#artist-split-#{credit.id}[href="/artists/#{credit.id}/split"]))

    {:ok, edit, _html} =
      view
      |> form("#artist-rename-#{credit.id}", %{name: "Korn and the Dust Brothers"})
      |> render_submit()
      |> follow_redirect(conn)

    # Straight to the preview: nothing's written until it's approved there.
    refute has_element?(edit, "#artist-editor")
    assert has_element?(edit, "#tag-preview")
  end
end
