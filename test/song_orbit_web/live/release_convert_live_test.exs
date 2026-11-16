defmodule SongOrbitWeb.ReleaseConvertLiveTest do
  # Converts with the real ffmpeg and mutagen.
  use SongOrbitWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Library, Repo}
  alias SongOrbit.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    SongOrbit.Conversion.Ffmpeg.forget()
    admin = SongOrbit.AccountsFixtures.scope_fixture(:admin)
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

      {:ok, convert, _html} = live(conn, ~p"/releases/#{release.id}/convert")
      assert has_element?(convert, "#convert-root option[selected]", "Phone")
      assert has_element?(convert, "#convert-files tr[data-action=convert]")
      assert has_element?(convert, "#convert-size", "free on Phone")

      convert |> form("#convert-form", %{"format" => "opus"}) |> render_change()
      assert render(convert) =~ ".opus"

      {:ok, progress, _html} =
        convert |> element("#convert-go") |> render_click() |> follow_redirect(conn)

      assert has_element?(progress, "#conversion-status[data-status=running]")
      Oban.drain_queue(queue: :conversion)
      assert has_element?(progress, "#conversion-status[data-status=done]")
      assert has_element?(progress, "#conversion-files li[data-status=done]")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "can't convert", %{conn: conn, release: release} do
      assert {:error, {:redirect, _}} = live(conn, ~p"/releases/#{release.id}/convert")
    end
  end
end
