defmodule SongOrbitWeb.RipsLiveTest do
  use SongOrbitWeb.ConnCase, async: false
  use Oban.Testing, repo: SongOrbit.Repo

  import Phoenix.LiveViewTest

  alias SongOrbit.Repo
  alias SongOrbit.Catalogue.Release
  alias SongOrbit.RipLogs.Log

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

    %{release: release, good: good, bad: bad, stray: stray}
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
    assert_enqueued(worker: SongOrbit.RipLogs.Worker, args: %{"release_id" => release.id})
  end

  test "Rip problems lists only the logs with problems", %{conn: conn, release: release, bad: bad} do
    {:ok, view, _html} = live(conn, ~p"/releases/rips")

    assert has_element?(view, "#rips-#{release.id}", "Blackjazz")
    assert has_element?(view, "#rips-#{release.id}", "Disc 2")
    assert has_element?(view, "#rips-#{release.id}", "edited after ripping")
    refute has_element?(view, "#rips-#{release.id}", "(1).log")
    assert bad.problems != []
  end

  test "Needs attention counts the Release", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#attention-rips", "Rip problems")
  end
end
