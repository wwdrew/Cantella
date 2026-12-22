defmodule CantellaWeb.Catalogue.RenameAllLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Library, Renaming, Repo}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  setup :log_in_editor

  test "lists what would be renamed, and renames it all after asking", %{conn: conn, tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- ["1", "2"] do
      audio_file!(Path.join([dir, "rips", "bj", "track#{n}.flac"]),
        tags: %{
          artist: "Shining",
          album_artist: "Shining",
          album: "Blackjazz",
          date: "2010",
          title: "Song #{n}",
          track: n
        },
        seconds: 0.1 * String.to_integer(n)
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    {:ok, view, _} = live(conn, ~p"/releases/rename")
    render_async(view, 10_000)

    assert has_element?(view, "#rename-all", "1 release has")
    assert has_element?(view, "#rename-rows", "Blackjazz")

    view |> element("#rename-all-ask") |> render_click()
    assert has_element?(view, "#rename-all-confirm", "Rename 2 files now")
    view |> element("#rename-all-yes") |> render_click()
    Oban.drain_queue(queue: :tags, with_safety: false)

    release = Repo.get_by!(Release, title: "Blackjazz")
    {:ok, release} = Cantella.Catalogue.get_release(admin, release.id)
    assert Renaming.mismatched(release) == 0
  end
end
