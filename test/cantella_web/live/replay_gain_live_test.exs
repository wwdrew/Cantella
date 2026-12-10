defmodule CantellaWeb.ReplayGainLiveTest do
  use CantellaWeb.ConnCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Phoenix.LiveViewTest
  import CantellaWeb.WorklistHelpers

  alias Cantella.{Repo, ReplayGain}
  alias Cantella.Catalogue.{Recording, Release, Track}
  alias Cantella.Library.{AudioFile, StorageRoot}
  alias Cantella.ReplayGain.Set

  setup :log_in_editor

  setup do
    root = Repo.insert!(%StorageRoot{name: "Music", path: "/music"})

    # Blackjazz has no ReplayGain; Cowboys from Hell's is ReplayGain 1.
    releases =
      for {title, tags} <- [
            {"Blackjazz", %{}},
            {"Cowboys from Hell",
             %{
               "REPLAYGAIN_TRACK_GAIN" => ["-9.00 dB"],
               "REPLAYGAIN_ALBUM_GAIN" => ["-9.00 dB"],
               "REPLAYGAIN_REFERENCE_LOUDNESS" => ["89.0 dB"]
             }}
          ] do
        release = Repo.insert!(%Release{title: title, grouping_key: title})
        recording = Repo.insert!(%Recording{title: "One"})

        track =
          Repo.insert!(%Track{
            release_id: release.id,
            recording_id: recording.id,
            title: "One",
            track_number: 1,
            position_key: "1-1"
          })

        file =
          Repo.insert!(%AudioFile{
            storage_root_id: root.id,
            relative_path: "#{title}/01.flac",
            format: :flac,
            codec: "flac",
            size: 1,
            mtime: ~U[2026-01-01 00:00:00Z],
            last_seen_at: DateTime.utc_now(),
            track_id: track.id,
            audio_hash: "audio",
            tags: tags
          })

        Repo.insert!(%Set{
          release_id: release.id,
          storage_root_id: root.id,
          kind: "flac/flac",
          audio_key: "key",
          files: %{file.id => %{"lufs" => -9.9, "peak" => 1.06}},
          album_lufs: -10.0,
          album_peak: 1.06,
          tracks: 1,
          release_tracks: 1,
          measured_at: ~U[2026-11-17 10:00:00Z]
        })

        :ok = ReplayGain.refresh_status(release.id)
        release
      end

    %{releases: releases}
  end

  test "a Release's page shows its measurement beside its tags, and writes it", %{
    conn: conn,
    releases: [blackjazz, cowboys]
  } do
    {:ok, view, _html} = live(conn, ~p"/releases/#{blackjazz.id}")

    assert has_element?(view, "#replaygain [data-status=missing]", "No ReplayGain")

    assert has_element?(
             view,
             "#replaygain .replaygain-album",
             "Album gain -8.00 dB, true peak 1.060"
           )

    assert has_element?(view, "#replaygain .replaygain-tags", "None")

    view |> element("#replaygain-write", "Write ReplayGain") |> render_click()
    assert_enqueued(worker: Cantella.Tagging.TagWriteWorker)

    # Its Tag Change opens, written or not.
    change = Cantella.Repo.get_by!(Cantella.Tagging.TagChange, kind: :replaygain)
    {:ok, page, _html} = live(conn, ~p"/tags/changes/#{change.id}")
    assert render(page) =~ "ReplayGain"

    Oban.drain_queue(queue: :tags)
    {:ok, page, _html} = live(conn, ~p"/tags/changes/#{change.id}")
    assert render(page) =~ "ReplayGain"

    {:ok, view, _html} = live(conn, ~p"/releases/#{cowboys.id}")
    assert has_element?(view, "#replaygain [data-status=outdated]", "out of date")
    assert has_element?(view, "#replaygain .replaygain-tags", "(ReplayGain 1)")
    assert has_element?(view, "#replaygain-write", "Update ReplayGain")
  end

  test "the list, and writing all", %{conn: conn, releases: [blackjazz, cowboys]} do
    {:ok, view, _html} = live(conn, ~p"/releases/replaygain")
    assert has_element?(view, "#replaygain-help", "volume")
    open_artists(view)

    assert has_element?(view, "#replaygain-#{blackjazz.id}", "No ReplayGain")
    assert has_element?(view, "#replaygain-#{cowboys.id}", "out of date")

    view |> element("#replaygain-write-all") |> render_click()
    assert [_, _] = all_enqueued(worker: Cantella.Tagging.TagWriteWorker)
  end

  test "Needs attention", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    render_async(view, 5_000)
    assert has_element?(view, "#attention-replaygain-missing", "No ReplayGain")
    assert has_element?(view, "#attention-replaygain-outdated", "ReplayGain is out of date")
  end
end
