defmodule CantellaWeb.FileFactsLiveTest do
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Cantella.{ExternalLink, Repo}
  alias Cantella.AcoustID.Fingerprint
  alias Cantella.Catalogue.{Artist, Recording, Release, Track}
  alias Cantella.Library.{AudioFile, StorageRoot}

  setup :log_in_editor

  @catalogue_mbid "11111111-1111-4111-8111-111111111111"
  @acoustid_mbid "22222222-2222-4222-8222-222222222222"

  setup do
    root = Repo.insert!(%StorageRoot{name: "Music", path: "/music"})
    shining = Repo.insert!(%Artist{name: "Shining", name_key: "shining"})

    release =
      Repo.insert!(%Release{title: "Blackjazz", grouping_key: "blackjazz", artist_id: shining.id})

    recording =
      Repo.insert!(%Recording{
        title: "Fisheye",
        artist_id: shining.id,
        musicbrainz_id: @catalogue_mbid
      })

    track =
      Repo.insert!(%Track{
        release_id: release.id,
        recording_id: recording.id,
        title: "Fisheye",
        track_number: 2,
        position_key: "1-2"
      })

    file = fn path, format, codec, hash ->
      Repo.insert!(%AudioFile{
        storage_root_id: root.id,
        relative_path: path,
        format: format,
        codec: codec,
        size: 1,
        mtime: ~U[2026-01-01 00:00:00Z],
        last_seen_at: DateTime.utc_now(),
        track_id: track.id,
        audio_hash: hash,
        bitrate: 900_000,
        sample_rate: 44_100,
        tags: %{"TITLE" => ["Fisheye"], "ISRC" => ["NOX001000002"]}
      })
    end

    flac = file.("Shining/Blackjazz/02 Fisheye.flac", :flac, "flac", "flac-audio")
    aac = file.("Phone/Blackjazz/02 Fisheye.m4a", :m4a, "aac", "aac-audio")

    %{release: release, track: track, flac: flac, aac: aac}
  end

  test "Identity: the Track, its Recording, AcoustID and ISRC, and the Track's other files", %{
    conn: conn,
    flac: flac,
    aac: aac
  } do
    Repo.insert!(%Fingerprint{
      audio_hash: "flac-audio",
      outcome: :identified,
      score: 0.97,
      recording_mbid: @catalogue_mbid,
      acoustid_id: "33333333-3333-4333-8333-333333333333",
      looked_up_at: ~U[2026-11-17 09:00:00Z]
    })

    {:ok, view, _html} = live(conn, ~p"/library/files/#{flac.id}")

    assert has_element?(view, "#identity-track", "Track 2, Fisheye, on")
    assert has_element?(view, "#identity-track a", "Blackjazz")
    assert has_element?(view, "#identity-recording a[href$='#{@catalogue_mbid}']")

    assert has_element?(
             view,
             "#identity-acoustid[data-outcome=identified]",
             "Identified (score 97%)"
           )

    assert has_element?(view, "#identity-acoustid", "the catalogue's Recording")
    assert has_element?(view, "#identity-isrc", "NOX001000002")
    refute has_element?(view, "#file-attention")

    assert has_element?(view, "#file-switcher a[href='/library/files/#{aac.id}']")
    assert has_element?(view, "#file-no-rip", "No rip log describes this file.")

    {:ok, view, _html} = live(conn, ~p"/library/files/#{aac.id}")
    assert has_element?(view, "#file-switcher a[href='/library/files/#{flac.id}']")
    assert has_element?(view, "#identity-acoustid", "Not fingerprinted yet")
    assert has_element?(view, "#file-no-rip", "A lossy file can't be checked")
  end

  test "what's wrong shows once, at the top, with where to fix it", %{
    conn: conn,
    release: release,
    flac: flac
  } do
    Repo.insert!(%Fingerprint{
      audio_hash: "flac-audio",
      outcome: :identified,
      score: 0.95,
      recording_mbid: @acoustid_mbid,
      looked_up_at: ~U[2026-11-17 09:00:00Z]
    })

    {:ok, view, _html} = live(conn, ~p"/library/files/#{flac.id}")

    assert has_element?(view, "#identity-acoustid", "not the catalogue's Recording")
    assert has_element?(view, "#file-attention", "a different recording from the catalogue's")
    assert has_element?(view, "#file-attention a[href='/releases/#{release.id}']")
  end

  test "its Release elsewhere: MusicBrainz, Discogs, and your collection", %{
    conn: conn,
    release: release,
    flac: flac
  } do
    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "discogs",
      external_id: "2131338",
      name: "Shining – Blackjazz",
      status: :linked,
      origin: :tags
    })

    {:ok, view, _html} = live(conn, ~p"/library/files/#{flac.id}")

    assert has_element?(view, "#web-discogs a[href*='2131338']", "Shining – Blackjazz")
    assert has_element?(view, "#web-musicbrainz", "not linked")
    assert has_element?(view, "#web-your-discogs", "not in it")
  end

  test "a Release's track row links its files and expands to the best file's facts", %{
    conn: conn,
    release: release,
    track: track,
    flac: flac
  } do
    {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}")

    assert has_element?(view, "#track-#{track.id} a[href='/library/files/#{flac.id}']", "FLAC")
    refute has_element?(view, "#track-detail-#{track.id}")

    view |> element("#toggle-track-#{track.id}") |> render_click()

    assert has_element?(view, "#toggle-track-#{track.id}[aria-expanded='true']")
    assert has_element?(view, "#track-detail-#{track.id}")
  end
end
