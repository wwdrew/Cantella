defmodule CantellaWeb.ReleaseConvertLiveTest do
  # Converts with the real ffmpeg and mutagen.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.AudioFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    Cantella.Conversion.Ffmpeg.forget()
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)
    music = Path.join(dir, "music")
    File.mkdir_p!(Path.join(dir, "phone"))

    for n <- [1, 2] do
      audio_file!(Path.join([music, "Blackjazz", "#{n}.flac"]),
        tags: %{
          artist: "Shining",
          album_artist: "Shining",
          album: "Blackjazz",
          title: "T#{n}",
          track: n
        },
        seconds: 1 + n / 10
      )
    end

    audio_file!(Path.join([music, "Grindstone", "1.flac"]),
      tags: %{
        artist: "Shining",
        album_artist: "Shining",
        album: "Grindstone",
        title: "Fight Your Way",
        track: 1
      },
      seconds: 1.5
    )

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: music})
    {:ok, _} = Library.create_storage_root(admin, %{name: "Phone", path: Path.join(dir, "phone")})
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    %{release: Repo.get_by!(Release, title: "Blackjazz")}
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "previews, converts, and watches the Copies being made", %{conn: conn, release: release} do
      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")
      assert has_element?(page, "#convert-release")

      # Opens in place on the Release page.
      page |> element("#convert-release") |> render_click()
      convert = page
      assert has_element?(convert, "#convert-root option[selected]", "Phone")
      assert has_element?(convert, ".convert-files tr[data-action=convert]")
      assert has_element?(convert, "#convert-size", "free on Phone")

      convert |> form("#convert-form", %{"format" => "opus"}) |> render_change()
      assert render(convert) =~ ".opus"

      convert |> element("#convert-go") |> render_click()
      {path, _flash} = assert_redirect(convert)
      {:ok, progress, _html} = live(conn, path)

      assert has_element?(progress, "#conversion-status[data-status=running]")
      Oban.drain_queue(queue: :conversion)
      assert has_element?(progress, "#conversion-status[data-status=done]")
      assert has_element?(progress, ".conversion-files li[data-status=done]")
    end
  end

  describe "as an Editor, into the originals' own root" do
    setup :log_in_editor

    test "each file is skipped with why, not left out", %{conn: conn, release: release} do
      music = Repo.get_by!(Cantella.Library.StorageRoot, name: "Music")
      {:ok, convert, _html} = live(conn, ~p"/releases/#{release.id}?panel=convert")

      convert |> form("#convert-form", %{"root" => music.id}) |> render_change()

      refute has_element?(convert, ".convert-files")
      assert has_element?(convert, ".convert-skipped li", "already in Music")
      assert render(convert) =~ "Blackjazz/1.flac"
    end

    test "with only one Storage Root, it says Copies need another", %{
      conn: conn,
      release: release
    } do
      Repo.delete!(Repo.get_by!(Cantella.Library.StorageRoot, name: "Phone"))
      {:ok, convert, _html} = live(conn, ~p"/releases/#{release.id}?panel=convert")

      assert has_element?(convert, "#convert-error", "Storage Root of their own")
      assert has_element?(convert, "#convert-error a[href='/settings/storage-roots']")
    end
  end

  describe "as an Editor, many at once" do
    setup :log_in_editor

    test "selects Releases, converts them together, and cancels what's left", %{conn: conn} do
      {:ok, list, _html} = live(conn, ~p"/releases")
      list |> element("#releases-select") |> render_click()

      for title <- ["Blackjazz", "Grindstone"] do
        id = Repo.get_by!(Release, title: title).id
        # A click selects the album, laid over it, rather than opening it.
        list |> element("#select-#{id}") |> render_click()
        assert has_element?(list, ~s(#select-#{id}[aria-pressed="true"]))
      end

      # And again unselects it.
      blackjazz = Repo.get_by!(Release, title: "Blackjazz").id
      list |> element("#select-#{blackjazz}") |> render_click()
      assert has_element?(list, ~s(#select-#{blackjazz}[aria-pressed="false"]))
      list |> element("#select-#{blackjazz}") |> render_click()

      {:ok, convert, _html} =
        list
        |> element("#releases-convert", "Convert 2 Releases")
        |> render_click()
        |> follow_redirect(conn)

      assert has_element?(convert, "h3", "Grindstone")
      assert has_element?(convert, "#convert-go", "Convert 3 files")

      convert |> element("#convert-go") |> render_click()
      {path, _flash} = assert_redirect(convert)
      {:ok, progress, _html} = live(conn, path)

      # Each Copy's job is in Activity, linked to this page.
      {:ok, %{active: active}} =
        Cantella.Activity.list_jobs(Cantella.AccountsFixtures.scope_fixture(:viewer))

      converting = Enum.filter(active, &(&1.label =~ "Convert"))
      assert length(converting) == 3
      assert Enum.all?(converting, &(&1.link =~ "/conversions/"))

      progress |> element("#conversion-cancel") |> render_click()
      assert has_element?(progress, "#conversion-status[data-status=cancelled]")
      assert has_element?(progress, ".conversion-files li[data-status=cancelled]")
      assert %{success: 0} = Oban.drain_queue(queue: :conversion)
    end

    test "an Artist's Releases, from its page", %{conn: conn} do
      shining = Repo.get_by!(Cantella.Catalogue.Artist, name: "Shining")
      {:ok, page, _html} = live(conn, ~p"/artists/#{shining.id}")

      {:ok, convert, _html} =
        page |> element("#convert-artist") |> render_click() |> follow_redirect(conn)

      assert has_element?(convert, "h3", "Blackjazz")
      assert has_element?(convert, "h3", "Grindstone")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "can't convert", %{conn: conn, release: release} do
      assert {:error, {:redirect, _}} = live(conn, ~p"/releases/#{release.id}/convert")

      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}?panel=convert")
      refute has_element?(page, "#convert-panel")
    end
  end
end
