defmodule SongOrbitWeb.Settings.RipsLiveTest do
  # Settings are app-wide.
  use SongOrbitWeb.ConnCase, async: false
  use Oban.Testing, repo: SongOrbit.Repo

  import Phoenix.LiveViewTest

  alias SongOrbit.{Repo, RipLogs}
  alias SongOrbit.Catalogue.Release
  alias SongOrbit.Library.{AudioFile, StorageRoot}
  alias SongOrbit.RipLogs.{Verification, VerifyWorker}

  setup do
    root = Repo.insert!(%StorageRoot{name: "Music", path: "/music"})

    # Blackjazz checked 40 days ago, Cowboys from Hell yesterday.
    releases =
      for {title, days, verdict} <- [
            {"Blackjazz", 40, :matches},
            {"Cowboys from Hell", 1, :mismatch}
          ] do
        release = Repo.insert!(%Release{title: title, grouping_key: title})

        file =
          Repo.insert!(%AudioFile{
            storage_root_id: root.id,
            relative_path: "#{title}/01.flac",
            format: :flac,
            size: 1,
            mtime: ~U[2026-01-01 00:00:00Z],
            last_seen_at: DateTime.utc_now()
          })

        Repo.insert!(%Verification{
          audio_file_id: file.id,
          release_id: release.id,
          verdict: verdict,
          checked_at: DateTime.add(DateTime.utc_now(:second), -days, :day)
        })

        release
      end

    %{releases: releases}
  end

  test "the audit checks again only what's older than its interval", %{
    releases: [blackjazz, cowboys]
  } do
    assert RipLogs.audit_days() == 30
    :ok = RipLogs.perform(%{"task" => "audit"})

    assert_enqueued(worker: VerifyWorker, args: %{"release_id" => blackjazz.id, "force" => true})
    refute_enqueued(worker: VerifyWorker, args: %{"release_id" => cowboys.id})
  end

  describe "the page" do
    setup :log_in_admin

    test "shows how checks stand, and saves how often and how many", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/rips")

      assert has_element?(view, "#rips-status", "1 match their log")
      assert has_element?(view, "#rips-status", "1 differ from it")

      view |> form("#rips-audit-form", %{"days" => "7"}) |> render_submit()
      assert RipLogs.audit_days() == 7

      view |> form("#rips-audit-form", %{"days" => "500"}) |> render_submit()
      assert render(view) =~ "Give a number from 0 to 365."
      assert RipLogs.audit_days() == 7

      view |> form("#rips-concurrency-form", %{"n" => "3"}) |> render_submit()
      assert RipLogs.concurrency() == 3

      view |> form("#rips-audit-form", %{"days" => "0"}) |> render_submit()
      :ok = RipLogs.perform(%{"task" => "audit"})
      refute_enqueued(worker: VerifyWorker)

      view |> form("#rips-audit-form", %{"days" => ""}) |> render_submit()
      view |> form("#rips-concurrency-form", %{"n" => ""}) |> render_submit()
      assert RipLogs.audit_days() == 30
      assert RipLogs.concurrency() == 1
    end

    test "switches AccurateRip and CTDB off and on", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/rips")
      assert RipLogs.database_on?("ctdb")

      view |> element("#rips-database-ctdb") |> render_click()
      refute RipLogs.database_on?("ctdb")
      assert RipLogs.database_on?("accuraterip")

      view |> element("#rips-database-ctdb") |> render_click()
      assert RipLogs.database_on?("ctdb")
    end

    test "checks everything now", %{conn: conn, releases: [blackjazz, cowboys]} do
      {:ok, view, _html} = live(conn, ~p"/settings/rips")
      view |> element("#rips-audit-now") |> render_click()

      for release <- [blackjazz, cowboys] do
        assert_enqueued(
          worker: VerifyWorker,
          args: %{"release_id" => release.id, "force" => true}
        )
      end
    end
  end

  test "only Admins", %{conn: conn} do
    %{conn: conn} = log_in_editor(%{conn: conn})
    assert {:error, {:redirect, _}} = live(conn, ~p"/settings/rips")
  end
end
