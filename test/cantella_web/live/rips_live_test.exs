defmodule CantellaWeb.RipsLiveTest do
  use CantellaWeb.ConnCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Phoenix.LiveViewTest
  import CantellaWeb.WorklistHelpers

  alias Cantella.Repo
  alias Cantella.Catalogue.Release
  alias Cantella.Library.{AudioFile, StorageRoot}
  alias Cantella.RipLogs.{Log, Lookup, Verification}

  setup :log_in_editor

  setup do
    release = Repo.insert!(%Release{title: "Blackjazz", grouping_key: "blackjazz"})

    track = fn n, problems ->
      %{
        "number" => n,
        "test_crc" => "11111111",
        "copy_crc" => if(problems == [], do: "11111111", else: "22222222"),
        "accuraterip" => %{"status" => "accurate", "confidence" => 12, "version" => 2},
        "problems" => problems
      }
    end

    good =
      Repo.insert!(%Log{
        release_id: release.id,
        path: "/music/Blackjazz [IOGMAR 016]/Blackjazz [IOGMAR 016] (1).log",
        ripper: "EAC",
        version: "V1.0 beta 4",
        signature: :signed,
        drive: "PLEXTOR PX-716A",
        read_offset: 30,
        secure: true,
        disc_number: 1,
        tracks: [track.(1, []), track.(2, [])]
      })

    bad =
      Repo.insert!(%Log{
        release_id: release.id,
        path: "/music/Blackjazz [IOGMAR 016]/Blackjazz [IOGMAR 016] (2).log",
        ripper: "XLD",
        signature: :edited,
        disc_number: 2,
        tracks: [track.(1, ["Test and Copy CRCs differ"])],
        problems: [
          "The log was edited after ripping: its signature doesn't match",
          "Track 1: Test and Copy CRCs differ"
        ]
      })

    stray =
      Repo.insert!(%Log{
        release_id: release.id,
        path: "/music/Blackjazz [IOGMAR 016]/old.log",
        ripper: "EAC",
        signature: :unsigned,
        unplaced: "It doesn't match any disc here"
      })

    root = Repo.insert!(%StorageRoot{name: "Music", path: "/music"})

    [one, two] =
      for n <- [1, 2] do
        Repo.insert!(%AudioFile{
          storage_root_id: root.id,
          relative_path: "Blackjazz [IOGMAR 016]/0#{n}.flac",
          format: :flac,
          size: 1,
          mtime: ~U[2026-01-01 00:00:00Z],
          last_seen_at: DateTime.utc_now()
        })
      end

    good =
      good
      |> Ecto.Changeset.change(
        tracks: [
          Map.put(track.(1, []), "audio_file_ids", [one.id]),
          Map.put(track.(2, []), "audio_file_ids", [two.id])
        ]
      )
      |> Repo.update!()

    for {file, verdict} <- [{one, :matches}, {two, :mismatch}] do
      Repo.insert!(%Verification{
        audio_file_id: file.id,
        release_id: release.id,
        rip_log_id: good.id,
        verdict: verdict,
        checked_at: ~U[2026-11-17 09:00:00Z]
      })
    end

    %{release: release, good: good, bad: bad, stray: stray, one: one, two: two}
  end

  test "a Release's page shows each log's rip, disc by disc", %{
    conn: conn,
    release: release,
    good: good,
    bad: bad,
    stray: stray
  } do
    {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}")

    assert has_element?(view, "#rip-log-#{good.id}[data-disc='1']", "Disc 1")
    assert has_element?(view, "#rip-log-#{good.id}", "PLEXTOR PX-716A")
    assert has_element?(view, "#rip-log-#{good.id}", "read offset +30")
    assert has_element?(view, "#rip-log-#{good.id} .rip-signature[data-signature=signed]")
    assert has_element?(view, "#rip-log-#{good.id} tr[data-track='1']", "Agree (11111111)")
    assert has_element?(view, "#rip-log-#{good.id} tr[data-track='1']", "Accurate, confidence 12")
    refute has_element?(view, "#rip-log-#{good.id} .rip-problems")

    assert has_element?(view, "#rip-log-#{bad.id} .rip-signature[data-signature=edited]")
    assert has_element?(view, "#rip-log-#{bad.id} .rip-problems", "Test and Copy CRCs differ")

    assert has_element?(view, "#rip-log-#{stray.id} .rip-unplaced", "doesn't match any disc here")

    view |> element("#rip-read-again") |> render_click()
    assert_enqueued(worker: Cantella.RipLogs.Worker, args: %{"release_id" => release.id})
  end

  test "each track's file, checked against its log", %{
    conn: conn,
    release: release,
    good: good
  } do
    {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}")

    assert has_element?(
             view,
             "#rip-verdicts-#{good.id}",
             "1 match their log, 1 differ from it. Checked 17 Nov 2026"
           )

    assert has_element?(
             view,
             "#rip-log-#{good.id} tr[data-track='1'] .rip-verdict[data-verdict=matches]",
             "Matches its log"
           )

    assert has_element?(
             view,
             "#rip-log-#{good.id} tr[data-track='2'] .rip-verdict[data-verdict=mismatch]",
             "Differs from its log"
           )

    view |> element("#rip-verify-now") |> render_click()

    assert_enqueued(
      worker: Cantella.RipLogs.VerifyWorker,
      args: %{"release_id" => release.id, "force" => true}
    )
  end

  test "what AccurateRip and CTDB say, track by track", %{
    conn: conn,
    release: release,
    good: good,
    one: one,
    two: two
  } do
    toc = [
      %{"track" => 1, "start" => 0, "end" => 99},
      %{"track" => 2, "start" => 100, "end" => 199}
    ]

    good =
      good
      |> Ecto.Changeset.change(
        toc: toc,
        audio_tracks: 2,
        tracks: Enum.map(good.tracks, &Map.put(&1, "position", &1["number"]))
      )
      |> Repo.update!()

    for {file, crc} <- [{one, "11111111"}, {two, "22222222"}] do
      Repo.get!(Verification, file.id)
      |> Ecto.Changeset.change(computed: %{"ar_v1" => "0", "ar_v2" => crc, "ctdb_crc" => crc})
      |> Repo.update!()
    end

    Repo.insert!(%Lookup{
      toc: Cantella.RipLogs.lookup_key(good),
      accuraterip: %{
        "status" => "found",
        "submissions" => [
          [%{"crc" => "11111111", "confidence" => 87}, %{"crc" => "99999999", "confidence" => 87}]
        ]
      },
      ctdb: %{"status" => "not_found"},
      fetched_at: ~U[2026-11-17 09:30:00Z]
    })

    {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}")

    assert has_element?(
             view,
             "#rip-databases-#{good.id}",
             "AccurateRip: 1 of 2 tracks accurate, confidence up to 87 · CTDB: doesn't know this pressing"
           )

    assert has_element?(
             view,
             "#rip-log-#{good.id} tr[data-track='1'] .rip-accuracy[data-accuracy=accurate]",
             "Accurate: AccurateRip 87"
           )

    assert has_element?(
             view,
             "#rip-log-#{good.id} tr[data-track='2'] .rip-accuracy[data-accuracy=disagrees]",
             "No one else's rip agrees"
           )

    {:ok, view, _html} = live(conn, ~p"/library/files/#{one.id}")
    assert has_element?(view, "#file-rip-accuracy[data-accuracy=accurate]", "AccurateRip 87")

    {:ok, view, _html} = live(conn, ~p"/releases/rips")
    open_artists(view)
    assert has_element?(view, "#disagreement-#{release.id}", "02.flac")
  end

  test "a file's page says how it compares with its rip log", %{conn: conn, one: one, two: two} do
    {:ok, view, _html} = live(conn, ~p"/library/files/#{one.id}")
    assert has_element?(view, "#file-rip[data-verdict=matches]", "Matches its log (EAC,")

    {:ok, view, _html} = live(conn, ~p"/library/files/#{two.id}")
    assert has_element?(view, "#file-rip[data-verdict=mismatch]", "audio has changed")
  end

  test "Rip problems lists only the logs with problems", %{conn: conn, release: release, bad: bad} do
    {:ok, view, _html} = live(conn, ~p"/releases/rips")
    open_artists(view)

    assert has_element?(view, "#rips-#{release.id}", "Blackjazz")
    assert has_element?(view, "#rips-#{release.id}", "Disc 2")
    assert has_element?(view, "#rips-#{release.id}", "edited after ripping")
    refute has_element?(view, "#rips-#{release.id}", "(1).log")
    assert bad.problems != []

    assert has_element?(view, "#mismatch-#{release.id}", "02.flac")
    refute has_element?(view, "#mismatch-#{release.id}", "01.flac")
  end

  test "Needs attention counts the Release and the Mismatch", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    render_async(view, 5_000)
    assert has_element?(view, "#attention-rips", "Rip problems")
    assert has_element?(view, "#attention-rip-mismatches", "Audio differs from its rip log")
  end

  test "lists .log files that couldn't be read", %{conn: conn} do
    release = Repo.get_by!(Release, title: "Blackjazz")

    Repo.insert!(%Cantella.RipLogs.Check{
      release_id: release.id,
      unread: ["/music/Blackjazz [IOGMAR 016]/notes.log"]
    })

    {:ok, view, _html} = live(conn, ~p"/releases/rips")
    open_artists(view)
    assert has_element?(view, "#unread-#{release.id}", "notes.log")

    {:ok, view, _html} = live(conn, ~p"/")
    render_async(view, 5_000)
    assert has_element?(view, "#attention-rips-unread", "Blackjazz")
  end
end
