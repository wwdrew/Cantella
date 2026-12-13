defmodule CantellaWeb.Catalogue.ReleaseNextStepsTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.AudioFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.Release

  setup :log_in_editor

  @moduletag :tmp_dir

  test "says what to do when files can't be named for lack of a track number", %{
    conn: conn,
    tmp_dir: dir
  } do
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    audio_file!(Path.join(dir, "Band/04-band-song-rec.flac"),
      tags: %{artist: "Band", album_artist: "Band", album: "Facelift", title: "song"},
      seconds: 0.1
    )

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    release = Repo.get_by!(Release, title: "Facelift")
    {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}")

    assert has_element?(view, "#next-steps", "What to do next")
    assert has_element?(view, "#next-steps", "can't be named yet")
    assert has_element?(view, "#release-issues-#{release.id}-unnameable-toggle")
  end
end
