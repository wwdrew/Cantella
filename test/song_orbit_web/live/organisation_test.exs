defmodule SongOrbitWeb.OrganisationTest do
  use SongOrbitWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Library, Naming, Repo}
  alias SongOrbit.Library.StorageRoot

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    audio_file!(Path.join(dir, "rip/03 - Exit Sun.flac"),
      tags: %{artist: "Shining", album: "Blackjazz", title: "Exit Sun", track: "3"}
    )

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    %{root: root}
  end

  describe "as an Admin" do
    setup :log_in_admin

    test "previews the library's pattern as it's typed, and saves it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/organisation")
      assert has_element?(view, "#library-preview", "Shining/Blackjazz/03 Exit Sun.flac")

      view
      |> form("#library-form", library: "%date%$if(%date%, - )%album%/%title%")
      |> render_change()

      assert has_element?(view, "#library-preview", "→ Blackjazz/Exit Sun.flac")

      view |> form("#library-form", library: "$foo(%title%)") |> render_change()
      assert has_element?(view, "#library-preview", "$foo isn't supported")

      view |> form("#library-form", library: "%album%/%title%") |> render_submit()
      assert Naming.library_pattern() == "%album%/%title%"
    end

    test "a Storage Root can have its own pattern", %{conn: conn, root: root} do
      {:ok, view, _html} = live(conn, ~p"/organisation")

      view
      |> form("#root-form-#{root.id}", pattern: "%artist% - %title%")
      |> render_submit()

      assert has_element?(view, "#root-preview-#{root.id}", "→ Shining - Exit Sun.flac")
      assert %StorageRoot{naming_pattern: "%artist% - %title%"} = Repo.reload!(root)
    end
  end

  test "Editors can see the patterns but not change them", %{conn: conn} do
    %{conn: conn} = log_in_editor(%{conn: conn})
    {:ok, view, _html} = live(conn, ~p"/organisation")
    assert has_element?(view, "#library-pattern-input[readonly]")
    refute has_element?(view, "#save-library")
  end
end
