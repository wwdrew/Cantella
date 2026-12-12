defmodule CantellaWeb.Library.AudioFileLiveTest do
  # Writes settings or Storage Roots other tests also write: run alone, or the
  # unique indexes deadlock.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Cantella.Repo
  alias Cantella.Library.{AudioFile, StorageRoot}
  alias Cantella.Library.FileHistory
  alias Cantella.TagSnapshots.TagSnapshot

  setup :log_in_viewer

  defp file!(attrs) do
    root =
      Repo.insert!(%StorageRoot{
        name: "Music #{System.unique_integer([:positive])}",
        path: "/music/#{System.unique_integer([:positive])}"
      })

    Repo.insert!(
      struct!(
        %AudioFile{
          storage_root_id: root.id,
          relative_path: "Low/01 Speed of Life.flac",
          format: :flac,
          size: 31_457_280,
          mtime: ~U[1977-01-14 00:00:00Z],
          last_seen_at: DateTime.utc_now()
        },
        attrs
      )
    )
  end

  test "shows technical info, every tag and picture summaries", %{conn: conn} do
    file =
      file!(
        codec: "flac",
        sample_rate: 44_100,
        bit_depth: 16,
        channels: 2,
        duration_ms: 166_000,
        bitrate: 1_411_000,
        tag_format: "Vorbis comments",
        tags: %{"TITLE" => ["Speed of Life"], "GENRE" => ["Art Rock", "Electronic"]},
        pictures: [
          %{
            "type" => "Front cover",
            "mime" => "image/jpeg",
            "size" => 782_556,
            "width" => 2987,
            "height" => 2987
          }
        ],
        inspected_at: DateTime.utc_now(:second)
      )

    {:ok, view, _html} = live(conn, ~p"/library/files/#{file.id}")

    assert has_element?(view, "#technical", "FLAC (flac)")
    assert has_element?(view, "#technical", "2:46")
    assert has_element?(view, "#technical", "44.1 kHz")
    assert has_element?(view, "#technical", "Stereo")
    assert has_element?(view, "#tags", "Vorbis comments")
    assert has_element?(view, "#tags", "Electronic")
    assert has_element?(view, "#pictures", "Front cover · image/jpeg · 764.2 KB · 2987×2987")
  end

  test "explains files not yet read, or not readable", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/library/files/#{file!([]).id}")
    assert has_element?(view, "#not-inspected")

    Repo.delete_all(AudioFile)
    Repo.delete_all(StorageRoot)

    broken =
      file!(inspected_at: DateTime.utc_now(:second), inspection_error: "No readable audio stream")

    {:ok, view, _html} = live(conn, ~p"/library/files/#{broken.id}")
    assert has_element?(view, "#inspection-error", "No readable audio stream")
  end

  test "sends unknown ids back to Files", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/library/files"}}} =
             live(conn, ~p"/library/files/#{Ecto.UUID.generate()}")
  end

  describe "Tag Snapshots" do
    test "shows the baseline and whether the audio has changed since", %{conn: conn} do
      audio = :crypto.hash(:sha256, "audio")
      file = file!(audio_hash: audio, inspected_at: DateTime.utc_now(:second))

      Repo.insert!(%TagSnapshot{
        audio_file_id: file.id,
        kind: :baseline,
        container: :flac,
        file_size: 31_457_280,
        file_hash: :crypto.hash(:sha256, "file"),
        audio_hash: audio,
        skeleton_hash: :crypto.hash(:sha256, "skeleton"),
        skeleton_size: 75_776
      })

      {:ok, view, _html} = live(conn, ~p"/library/files/#{file.id}")
      assert has_element?(view, "#baseline", "74.0 KB")
      assert has_element?(view, "#baseline", "Unchanged")

      assert has_element?(
               view,
               "#baseline",
               binary_part(Base.encode16(audio, case: :lower), 0, 16)
             )
    end

    test "says why there isn't one", %{conn: conn} do
      file = file!(snapshot_error: "Not a FLAC, MP3, MP4 or Ogg file")
      {:ok, view, _html} = live(conn, ~p"/library/files/#{file.id}")
      assert has_element?(view, "#no-snapshot", "won't change this file's tags")
    end
  end

  describe "history" do
    test "lists what happened to the file, newest first", %{conn: conn} do
      file = file!(%{})
      FileHistory.add_version!(file, :first_seen)
      FileHistory.add_version!(file, :moved, details: %{"from" => "Incoming/speed.flac"})

      {:ok, view, _html} = live(conn, ~p"/library/files/#{file.id}")

      assert has_element?(
               view,
               ~s(#history [data-kind="moved"]),
               "Moved from Incoming/speed.flac"
             )

      assert has_element?(view, ~s(#history [data-kind="first_seen"]))
      refute has_element?(view, "#accept-audio-change")
    end

    test "Viewers see an audio change but can't accept it", %{conn: conn} do
      file = file!(audio_changed_at: DateTime.utc_now(:second))
      {:ok, view, _html} = live(conn, ~p"/library/files/#{file.id}")
      assert has_element?(view, "#audio-changed")
      refute has_element?(view, "#accept-audio-change")
    end
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "accepts an audio change", %{conn: conn} do
      file = file!(audio_changed_at: DateTime.utc_now(:second))
      {:ok, view, _html} = live(conn, ~p"/library/files/#{file.id}")

      view |> element("#accept-audio-change") |> render_click()
      refute has_element?(view, "#audio-changed")
      assert has_element?(view, ~s(#history [data-kind="audio_reviewed"]))
      refute Repo.reload!(file).audio_changed_at
    end

    test "joins a possible move to the missing file it was", %{conn: conn} do
      {old, new} = possible_move!()
      {:ok, view, _html} = live(conn, ~p"/library/files/#{new.id}")

      assert has_element?(view, "#moved-from-#{old.id}", "Incoming/01.flac")

      assert {:error, {:live_redirect, %{to: to}}} =
               view |> element("#join-move-#{old.id}") |> render_click()

      assert to == ~p"/library/files/#{old.id}"
      refute Repo.get(AudioFile, new.id)
      assert %AudioFile{relative_path: "Low/01.flac", missing_since: nil} = Repo.reload!(old)
    end
  end

  describe "possible moves" do
    test "are shown to Viewers without the choice, and in Needs attention", %{conn: conn} do
      {old, new} = possible_move!()

      {:ok, view, _html} = live(conn, ~p"/library/files/#{new.id}")
      assert has_element?(view, "#possible-move", "Was this file moved?")
      assert has_element?(view, "#moved-from-#{old.id}")
      refute has_element?(view, "#join-move-#{old.id}")

      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)
      assert has_element?(view, "#attention-possible-moves", "Possible moves")
      assert has_element?(view, ~s(#attention-possible-moves a[href="/library/files/#{new.id}"]))
    end
  end

  # A missing file, and a file first seen after it with the same audio.
  # Both times come from here, as in a Scan, not the database's clock.
  defp possible_move! do
    hash = :crypto.strong_rand_bytes(32)
    now = DateTime.utc_now()

    old =
      file!(
        relative_path: "Incoming/01.flac",
        audio_hash: hash,
        last_seen_at: DateTime.add(now, -60),
        missing_since: DateTime.utc_now(:second)
      )

    new =
      Repo.insert!(%AudioFile{
        storage_root_id: old.storage_root_id,
        relative_path: "Low/01.flac",
        format: :flac,
        size: 1,
        mtime: DateTime.utc_now(:second),
        last_seen_at: now,
        first_seen_at: now,
        audio_hash: hash
      })

    FileHistory.add_version!(new, :first_seen)
    {old, new}
  end
end
