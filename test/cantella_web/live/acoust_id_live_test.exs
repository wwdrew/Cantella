defmodule CantellaWeb.AcoustIDLiveTest do
  # The key is app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
  import CantellaWeb.WorklistHelpers
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.AcoustIDFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.AcoustID.Fingerprint
  alias Cantella.Catalogue.{Release, Track}
  alias Cantella.Library.AudioFile

  @moduletag :tmp_dir

  describe "as an Editor" do
    setup :log_in_editor
    setup :identified_album

    test "a Release offers its tracks' IDs, previewed before writing", %{conn: conn, cd: cd} do
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")

      assert has_element?(
               page,
               "#suggested-track_ids[data-kind=gap]",
               "IDs for 2 tracks"
             )

      assert has_element?(page, "#suggested-track_ids", "from AcoustID")
      # Done in the "What to do next" box, not on another tab.
      assert has_element?(page, "#next-steps #suggested-track_ids")

      page |> form("#suggested-form", use: ["track_ids"]) |> render_submit()
      editor = page

      assert has_element?(editor, "#tag-preview", "MusicBrainz recording ID")
      assert has_element?(editor, "#tag-preview", "AcoustID ID")
    end
  end

  describe "as an Admin" do
    setup :log_in_admin
    setup :identified_album

    test "Integrations shows AcoustID", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(page, "#acoustid-status[data-status=connected]")
      assert has_element?(page, "#acoustid-identified", "2 of 2 tracks looked up")

      Application.delete_env(:cantella, :acoustid_key)
      {:ok, page, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(page, "#acoustid-status[data-status=not-configured]", "ACOUSTID_KEY")
    end
  end

  describe "doubtful matches" do
    @madness "4f6d1f6a-0000-4000-8000-000000000002"
    @madness_live "4f6d1f6a-0000-4000-8000-000000000003"

    setup :log_in_editor

    setup %{tmp_dir: dir} do
      connect_acoustid()
      admin = scope_fixture(:admin)
      music = Path.join(dir, "doubtful")
      File.mkdir_p!(music)

      {:ok, root} =
        Library.create_storage_root(admin, %{
          name: "Live #{System.unique_integer([:positive])}",
          path: music
        })

      audio_file!(Path.join([music, "hwp", "2.flac"]),
        tags: %{
          "artist" => "Shining",
          "album_artist" => "Shining",
          "album" => "Blackjazz Live at the Heavy Water Plant",
          "date" => "2024",
          "title" => "Exit Sun",
          "track" => "2"
        },
        seconds: 0.4
      )

      {:ok, _} = Library.start_scan(admin, root)
      Oban.drain_queue(queue: :scans)
      Oban.drain_queue(queue: :inspect)
      Oban.drain_queue(queue: :catalogue)

      file = Repo.one!(from f in AudioFile, where: f.storage_root_id == ^root.id)
      stub_acoustid(%{Base.encode16(file.audio_hash) => {0.96, [@madness, @madness_live]}})
      Oban.drain_queue(queue: :acoustid, with_safety: false, with_recursion: true)
      Oban.drain_queue(queue: :catalogue)

      %{print: Repo.get_by!(Fingerprint, audio_hash: file.audio_hash)}
    end

    test "Needs attention links to the queue; confirming identifies the recording", %{
      conn: conn,
      print: print
    } do
      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-acoustid-doubtful", "Recordings to identify")

      {:ok, page, _html} = live(conn, ~p"/library/acoustid")
      assert has_element?(page, "#acoustid-help", "Yes, this is it")
      open_artists(page)
      assert has_element?(page, "#acoustid-doubtful-#{print.id}")
      assert has_element?(page, "#acoustid-doubtful-#{print.id} [data-match]", "% match")

      page
      |> element("button[phx-click=acoustid-confirm][phx-value-recording='#{@madness_live}']")
      |> render_click()

      assert has_element?(page, "#acoustid-doubtful-empty")
      Oban.drain_queue(queue: :catalogue)

      track = Repo.get_by!(Track, title: "Exit Sun") |> Repo.preload(:recording)
      assert track.recording.musicbrainz_id == @madness_live
    end

    test "select files and take the best match for all of them", %{conn: conn, print: print} do
      {:ok, page, _html} = live(conn, ~p"/library/acoustid")

      page |> element("#select-mode") |> render_click()
      assert has_element?(page, "#bulk-stats", "0 of 1 files selected")
      assert has_element?(page, "#confirm-selected[disabled]")

      page |> element("#tick-all") |> render_click()
      assert has_element?(page, "#bulk-stats", "1 of 1 files selected")
      assert has_element?(page, "#bulk-row-#{print.id}", "best match:")

      page |> element("#confirm-selected") |> render_click()
      render_async(page)

      assert has_element?(page, "#acoustid-doubtful-empty")
      assert Repo.get!(Fingerprint, print.id).outcome == :identified
    end

    test "None of these clears the queue", %{conn: conn, print: print} do
      {:ok, page, _html} = live(conn, ~p"/library/acoustid")
      open_artists(page)

      page
      |> element("#acoustid-doubtful-#{print.id}-dismiss")
      |> render_click()

      assert has_element?(page, "#acoustid-doubtful-empty")
    end
  end

  defp identified_album(%{tmp_dir: dir}) do
    connect_acoustid()
    admin = scope_fixture(:admin)
    music = Path.join(dir, "identified")
    File.mkdir_p!(music)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: music
      })

    for {title, n} <- [{"The Madness and the Damage Done", 1}, {"Fisheye", 2}] do
      audio_file!(Path.join([music, "cd", "#{n}.flac"]),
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
      for f <- Repo.all(from f in AudioFile, where: f.storage_root_id == ^root.id),
          into: %{},
          do: {Base.encode16(f.audio_hash), {0.95, [uuid(f.relative_path)]}}

    stub_acoustid(answers)
    Oban.drain_queue(queue: :acoustid, with_safety: false, with_recursion: true)
    Oban.drain_queue(queue: :catalogue)
    %{cd: Repo.get_by!(Release, title: "Blackjazz")}
  end
end
