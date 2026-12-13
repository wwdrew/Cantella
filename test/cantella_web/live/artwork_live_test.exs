defmodule CantellaWeb.ArtworkLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import CantellaWeb.WorklistHelpers
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    # The cover chooser looks online as it opens: nothing is found.
    for client <- [Cantella.Artwork.Client, Cantella.Deezer.Client] do
      Req.Test.stub(client, &Req.Test.json(&1, %{}))
    end

    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for {album, image} <- [{"Cowboys", "testsrc"}, {"Spawn", nil}], n <- [1, 2] do
      folder = Path.join(dir, album)

      audio_file!(Path.join(folder, "#{n}.flac"),
        tags: %{"album" => album, "album_artist" => "A", "title" => "T#{n}", "track" => "#{n}"},
        seconds: n / 10
      )

      if image, do: image!(Path.join(folder, "Cover.jpg"), image, 600)
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :artwork)
    :ok
  end

  defp release(title), do: Repo.get_by!(Release, title: title)

  describe "as an Editor" do
    setup :log_in_editor

    test "works through art problems from Needs attention", %{conn: conn} do
      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-artwork", "Cowboys, Spawn")

      {:ok, page, _html} =
        overview
        |> element("#attention-artwork a")
        |> render_click()
        |> follow_redirect(conn, ~p"/releases/artwork")

      cowboys = "#artwork-#{release("Cowboys").id}"
      assert has_element?(page, "#artwork-help", "Keep as it is")
      refute has_element?(page, cowboys)
      open_artists(page)
      assert has_element?(page, "#{cowboys} [data-problem=folder_only]", "Folder only")
      assert has_element?(page, "#{cowboys} [data-warning=small]", "600px")
      assert has_element?(page, "#{cowboys} figure img[src^='/artwork/']")
      assert has_element?(page, "#artwork-#{release("Spawn").id} [data-problem=no_artwork]")

      assert has_element?(
               page,
               "#artwork-#{release("Spawn").id} [data-no-source]",
               "Link an edition first"
             )

      refute has_element?(page, "#artwork-#{release("Spawn").id}-fix")
      # Only Admins change the Small threshold.
      refute has_element?(page, "#artwork-min-size")

      page |> element("#artwork-rule-no_artwork") |> render_click()
      refute has_element?(page, cowboys)

      page |> element("#artwork-#{release("Spawn").id}-keep") |> render_click()
      assert has_element?(page, "#artwork-empty")

      page |> element("#artwork-rule-kept") |> render_click()
      page |> element("#artwork-#{release("Spawn").id}-unkeep") |> render_click()
      assert has_element?(page, "#artwork-empty")
    end

    test "a Release page says what's wrong with its cover where it's fixed", %{conn: conn} do
      path = ~p"/releases/#{release("Cowboys").id}"
      {:ok, page, _html} = live(conn, path <> "?fix=artwork")
      assert has_element?(page, "#next-steps #release-artwork [data-problem=folder_only]")
      refute has_element?(page, "#release-panel-sources #release-artwork")

      # Keep mine takes it off the list; Files remembers, and can undo it.
      page |> element("#release-artwork-keep") |> render_click()
      refute has_element?(page, "#next-steps #release-artwork")
      refute has_element?(page, "#release-to-fix", "Cover art")
      assert has_element?(page, "#release-panel-files #release-artwork [data-kept]")

      page |> element("#release-artwork-unkeep") |> render_click()
      assert has_element?(page, "#release-to-fix", "Cover art")
    end
  end

  describe "as an Admin" do
    setup :log_in_admin

    test "sets what Small means", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/releases/artwork")
      refute has_element?(page, "#artwork-min-size")
      page |> element("#artwork-settings-toggle") |> render_click()
      page |> form("#artwork-min-size", min_size: "500") |> render_submit()
      refute has_element?(page, "[data-warning=small]")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "can't open the page or Keep mine", %{conn: conn} do
      assert {:error, {:redirect, _}} = live(conn, ~p"/releases/artwork")
      {:ok, page, _html} = live(conn, ~p"/releases/#{release("Cowboys").id}?fix=artwork")
      assert has_element?(page, "#release-artwork [data-problem=folder_only]")
      refute has_element?(page, "#release-artwork-keep")
    end
  end
end
