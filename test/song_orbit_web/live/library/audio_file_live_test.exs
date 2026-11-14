defmodule SongOrbitWeb.Library.AudioFileLiveTest do
  use SongOrbitWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias SongOrbit.Repo
  alias SongOrbit.Library.{AudioFile, StorageRoot}

  setup :log_in_viewer

  defp file!(attrs) do
    root = Repo.insert!(%StorageRoot{name: "Music", path: "/music"})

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
end
