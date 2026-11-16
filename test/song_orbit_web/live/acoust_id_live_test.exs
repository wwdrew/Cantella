defmodule SongOrbitWeb.AcoustIDLiveTest do
  # The key is app-wide config, so these run apart from async tests.
  use SongOrbitWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures
  import SongOrbit.AcoustIDFixtures

  alias SongOrbit.{Library, Repo}
  alias SongOrbit.Catalogue.Release
  alias SongOrbit.Library.AudioFile

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_acoustid()
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for {title, n} <- [{"The Madness and the Damage Done", 1}, {"Fisheye", 2}] do
      audio_file!(Path.join([dir, "cd", "#{n}.flac"]),
        tags: %{
          "artist" => "Shining",
          "album_artist" => "Shining",
          "album" => "Blackjazz",
          "date" => "2010",
          "title" => title,
          "track" => "#{n}"
        },
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    answers =
      for f <- Repo.all(AudioFile),
          into: %{},
          do: {Base.encode16(f.audio_hash), {0.95, [uuid(f.relative_path)]}}

    stub_acoustid(answers)
    Oban.drain_queue(queue: :acoustid, with_safety: false, with_recursion: true)
    Oban.drain_queue(queue: :catalogue)
    %{cd: Repo.get_by!(Release, title: "Blackjazz")}
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "a Release offers its tracks' IDs, previewed before writing", %{conn: conn, cd: cd} do
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")

      assert has_element?(
               page,
               "#suggested-track_ids[data-kind=gap]",
               "recording and AcoustID IDs for 2 tracks"
             )

      assert has_element?(page, "#suggested-track_ids", "from AcoustID")

      {:ok, editor, _html} =
        page
        |> form("#suggested-form", use: ["track_ids"])
        |> render_submit()
        |> follow_redirect(conn)

      assert has_element?(editor, "#tag-preview", "MusicBrainz recording ID")
      assert has_element?(editor, "#tag-preview", "AcoustID ID")
    end
  end

  describe "as an Admin" do
    setup :log_in_admin

    test "Integrations shows AcoustID", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(page, "#acoustid-status[data-status=connected]")
      assert has_element?(page, "#acoustid-identified", "2 of 2 tracks looked up")

      Application.delete_env(:song_orbit, :acoustid_key)
      {:ok, page, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(page, "#acoustid-status[data-status=not-configured]", "ACOUSTID_KEY")
    end
  end
end
