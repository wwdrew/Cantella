defmodule CantellaWeb.ArtworkFixLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import CantellaWeb.WorklistHelpers
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for {album, pattern} <- [{"Cowboys", "testsrc"}, {"Spawn", "smptebars"}], n <- [1, 2] do
      folder = Path.join(dir, album)

      audio_file!(Path.join(folder, "#{n}.flac"),
        tags: %{"album" => album, "album_artist" => "A", "title" => "T#{n}", "track" => "#{n}"},
        seconds: n / 10
      )

      image!(Path.join(folder, "Cover.jpg"), pattern, 1200)
    end

    # Mixed: the folder and the files disagree.
    folder = Path.join(dir, "Mixed")
    image!(Path.join(folder, "folder.jpg"), "mandelbrot", 1200)
    embedded = image!(Path.join(dir, ".art/mixed.png"), "smptebars", 1200)

    for n <- [1, 2] do
      audio_file!(Path.join(folder, "#{n}.flac"),
        tags: %{"album" => "Mixed", "album_artist" => "A", "title" => "T#{n}", "track" => "#{n}"},
        seconds: n / 10
      )
      |> embed_picture!(embedded)
    end

    {:ok, _} = Library.start_scan(admin, root)
    drain()
    :ok
  end

  defp drain do
    for queue <- [:scans, :inspect, :catalogue, :artwork, :tags, :catalogue, :artwork],
        do: Oban.drain_queue(queue: queue)
  end

  defp release(title), do: Repo.get_by!(Release, title: title)

  # The sha of the Release's own picture the filter picks out.
  defp own(release, filter),
    do:
      release.id
      |> Cantella.Artwork.Fix.choices()
      |> Enum.find(&(&1.own && filter.(&1)))
      |> Map.fetch!(:sha256)

  describe "as an Editor" do
    setup :log_in_editor

    test "previews one fix and writes it", %{conn: conn} do
      cowboys = release("Cowboys")
      {:ok, list, _html} = live(conn, ~p"/releases/artwork")
      open_artists(list)

      {:ok, page, _html} =
        list
        |> element("#artwork-#{cowboys.id}-fix")
        |> render_click()
        |> follow_redirect(conn, ~p"/releases/#{cowboys.id}?panel=cover")

      # Opens in place on the Release; the cover goes to the files and folder.
      sha = own(cowboys, &(&1.folder != []))
      page |> element("#pick-both-#{sha}") |> render_click()
      page |> element("#preview-cover") |> render_click()
      assert has_element?(page, "#tag-preview", "Front cover 1000×1000")
      page |> element("#write-tags") |> render_click()
      refute has_element?(page, "#cover-panel")
      drain()

      {:ok, list, _html} = live(conn, ~p"/releases/artwork")
      open_artists(list)
      refute has_element?(list, "#artwork-#{cowboys.id}")
    end

    test "chooses the files' and the folder's pictures apart", %{conn: conn} do
      mixed = release("Mixed")
      {:ok, page, _html} = live(conn, ~p"/releases/#{mixed.id}?panel=cover")
      refute has_element?(page, "#tag-preview")

      # The folder's picture, in the files only: the folder isn't touched.
      folder = own(mixed, &(&1.folder == ["folder.jpg"]))
      files = own(mixed, &(&1.embedded == 2))
      page |> element("#pick-embed-#{folder}") |> render_click()
      page |> element("#preview-cover") |> render_click()
      refute has_element?(page, "#preview-folder")
      assert has_element?(page, "#tag-preview [data-file]")
      page |> element("#back-to-editor") |> render_click()

      # The files' picture, in the folder only: written beside folder.jpg,
      # which is left alone; the files aren't touched.
      page |> element("#clear-cover") |> render_click()
      page |> element("#pick-folder-#{files}") |> render_click()
      page |> element("#preview-cover") |> render_click()
      assert has_element?(page, "#preview-folder", "cover.png")
      assert has_element?(page, "#preview-notices", "folder.jpg in Mixed shows another picture")
      refute has_element?(page, "#tag-preview [data-file]")
    end

    test "approves several one-answer fixes together", %{conn: conn} do
      {:ok, list, _html} = live(conn, ~p"/releases/artwork")
      open_artists(list)
      refute has_element?(list, "#artwork-#{release("Mixed").id}-select")
      list |> element("#artwork-select-all") |> render_click()

      {:ok, page, _html} =
        list
        |> element("#artwork-fix-selected")
        |> render_click()
        |> follow_redirect(conn)

      assert has_element?(page, "#fix-#{release("Cowboys").id}", "2 files")
      assert has_element?(page, "#fix-#{release("Spawn").id}")
      page |> element("#write-all") |> render_click()
      drain()

      {:ok, list, _html} = live(conn, ~p"/releases/artwork")
      open_artists(list)
      assert has_element?(list, "#artwork-#{release("Mixed").id}")
      refute has_element?(list, "#artwork-#{release("Cowboys").id}")
      refute has_element?(list, "#artwork-#{release("Spawn").id}")
    end
  end

  describe "as an Admin" do
    setup :log_in_admin

    test "sets embedded sizes per format", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/releases/artwork")
      page |> element("#artwork-settings-toggle") |> render_click()
      page |> form("#artwork-embed-sizes", sizes: %{"flac" => "800"}) |> render_submit()
      assert Cantella.Artwork.embed_size("flac") == 800

      cowboys = release("Cowboys")
      {:ok, page, _html} = live(conn, ~p"/releases/#{cowboys.id}?panel=cover")
      page |> element("#pick-both-#{own(cowboys, &(&1.folder != []))}") |> render_click()
      page |> element("#preview-cover") |> render_click()
      assert has_element?(page, "#tag-preview", "Front cover 800×800")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "can't open a fix", %{conn: conn} do
      assert {:error, {:redirect, _}} = live(conn, ~p"/releases/#{release("Cowboys").id}/artwork")

      {:ok, page, _html} = live(conn, ~p"/releases/#{release("Cowboys").id}?panel=cover")
      refute has_element?(page, "#cover-panel")
    end
  end
end
