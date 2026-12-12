defmodule CantellaWeb.Library.AudioFilesLiveTest do
  # Writes settings or Storage Roots other tests also write: run alone, or the
  # unique indexes deadlock.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Cantella.Repo
  alias Cantella.Library.{AudioFile, StorageRoot}

  setup :log_in_viewer

  defp insert_files!(count) do
    root =
      Repo.insert!(%StorageRoot{
        name: "Music #{System.unique_integer([:positive])}",
        path: "/music/#{System.unique_integer([:positive])}"
      })

    now = DateTime.utc_now(:second)

    for n <- 1..count do
      Repo.insert!(%AudioFile{
        storage_root_id: root.id,
        relative_path: "Low/#{String.pad_leading("#{n}", 3, "0")}.flac",
        format: :flac,
        size: 31_457_280,
        mtime: now,
        last_seen_at: DateTime.utc_now()
      })
    end
  end

  test "says how to get files when there are none", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/library/files")
    assert has_element?(view, "#files-empty")
  end

  test "lists files a page at a time", %{conn: conn} do
    insert_files!(51)

    {:ok, view, _html} = live(conn, ~p"/library/files")
    assert has_element?(view, "#files", "Low/001.flac")
    assert has_element?(view, "#files", "30.0 MB")
    refute has_element?(view, "#files", "Low/051.flac")

    view |> element("#next-page") |> render_click()
    assert_patch(view, ~p"/library/files?page=2")
    assert has_element?(view, "#files", "Low/051.flac")
    refute has_element?(view, "#next-page")
  end

  test "searches paths by every word, in any case", %{conn: conn} do
    insert_files!(3)
    {:ok, view, _html} = live(conn, ~p"/library/files")

    view |> form("#files-search", q: "low 002") |> render_change()
    assert_patch(view, ~p"/library/files?q=low+002")
    assert has_element?(view, "#files", "Low/002.flac")
    refute has_element?(view, "#files", "Low/001.flac")
    assert has_element?(view, "#files-search-count", "1 Audio File")

    view |> form("#files-search", q: "nothing like this") |> render_change()
    assert has_element?(view, "#files-no-match")
  end

  test "anyone signed in can see it", %{conn: conn, user: user} do
    assert user.role == :viewer
    {:ok, _view, html} = live(conn, ~p"/library/files")
    assert html =~ "Files"
  end

  test "filters to missing Audio Files", %{conn: conn} do
    insert_files!(2)
    file = Repo.get_by!(AudioFile, relative_path: "Low/002.flac")
    Repo.update!(Ecto.Changeset.change(file, missing_since: DateTime.utc_now(:second)))

    {:ok, view, _html} = live(conn, ~p"/library/files?filter=missing")
    assert has_element?(view, "#files-filter", "1 missing Audio File")
    assert has_element?(view, "#files", "Low/002.flac")
    refute has_element?(view, "#files", "Low/001.flac")
    assert has_element?(view, ~s(#nav-files[aria-current="page"]))
  end
end
