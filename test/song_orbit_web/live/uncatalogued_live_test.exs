defmodule SongOrbitWeb.UncataloguedLiveTest do
  use SongOrbitWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Library, Repo}
  alias SongOrbit.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for {folder, album} <- [
          {"Cowboys from Hell (Custom Remaster)", "Cowboys from Hell"},
          {"Spawn", "Spawn"}
        ],
        n <- [1, 2] do
      audio_file!(Path.join([dir, folder, "#{n}.flac"]),
        tags: %{
          "album" => album,
          "album_artist" => "Pantera",
          "title" => "T#{n}",
          "track" => "#{n}"
        },
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    :ok
  end

  defp release(title), do: Repo.get_by!(Release, title: title)

  describe "as an Editor" do
    setup :log_in_editor

    test "takes the hint and marks it, with a note; then unmarks it", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/releases/#{release("Cowboys from Hell").id}")
      assert has_element?(page, "#uncatalogued-hint", "custom remaster (its folder says so)")

      page |> element("#uncatalogued-hint button", "Mark it as uncatalogued") |> render_click()
      assert has_element?(page, "#uncatalogued-form option[selected][value=custom_remaster]")

      page
      |> form("#uncatalogued-form", kind: "custom_remaster", note: "Fan remaster, 2019")
      |> render_submit()

      assert has_element?(
               page,
               "#uncatalogued-status [data-kind=custom_remaster]",
               "Custom remaster"
             )

      assert has_element?(page, "#uncatalogued-note", "Fan remaster, 2019")
      refute has_element?(page, "#uncatalogued-hint")

      page |> element("#uncatalogued-unmark") |> render_click()
      refute has_element?(page, "#uncatalogued-status")
    end

    test "marks a Release with no hint, and dismisses a hint", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/releases/#{release("Spawn").id}")
      refute has_element?(page, "#uncatalogued-hint")
      page |> element("#uncatalogued-mark") |> render_click()
      page |> form("#uncatalogued-form", kind: "own_recording") |> render_submit()
      assert has_element?(page, "#uncatalogued-status", "Own recording")

      {:ok, page, _html} = live(conn, ~p"/releases/#{release("Cowboys from Hell").id}")
      page |> element("#uncatalogued-dismiss") |> render_click()
      refute has_element?(page, "#uncatalogued-hint")
      assert has_element?(page, "#uncatalogued-mark")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "sees the mark but can't change it", %{conn: conn} do
      editor = scope_fixture(:editor)
      :ok = SongOrbit.Catalogue.Uncatalogued.mark(editor, release("Spawn").id, "bootleg")

      {:ok, page, _html} = live(conn, ~p"/releases/#{release("Spawn").id}")
      assert has_element?(page, "#uncatalogued-status", "Bootleg")
      refute has_element?(page, "#uncatalogued-unmark")
      refute has_element?(page, "#uncatalogued-mark")

      {:ok, page, _html} = live(conn, ~p"/releases/#{release("Cowboys from Hell").id}")
      refute has_element?(page, "#uncatalogued-hint")
    end
  end
end
