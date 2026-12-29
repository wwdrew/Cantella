defmodule Cantella.StageCountsTest do
  # The saved count is a library-wide setting.
  use CantellaWeb.ConnCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Phoenix.LiveViewTest

  alias Cantella.{Library, Repo, StageCounts}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir, conn: conn} do
    admin = scope_fixture(:admin)

    audio_file!(Path.join(dir, "Blackjazz/01.flac"),
      tags: %{artist: "Shining", album: "Blackjazz", title: "Fisheye", track: "1"}
    )

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})
    {:ok, _} = Library.start_scan(admin, root)
    for queue <- [:scans, :inspect, :catalogue], do: Oban.drain_queue(queue: queue)

    %{conn: log_in_user(conn, admin.user)}
  end

  test "the Overview counts albums by stage and lists them", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#stage-counts", "What's left")
    assert has_element?(view, "#stage-counts-refresh", "Count now")
    view |> element("#stage-counts-refresh") |> render_click()
    assert %{success: 1} = Oban.drain_queue(queue: :default, with_recursion: false)

    release = Repo.one!(Cantella.Catalogue.Release)
    assert %{total: 1, stages: stages} = StageCounts.get()
    assert [{stage, [id]}] = Enum.filter(stages, fn {_stage, ids} -> ids != [] end)
    assert id == release.id

    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#stage-#{stage}", "1")
    assert has_element?(view, "#stage-done", "0")

    {:ok, list, _} = live(conn, ~p"/releases?#{[stage: stage]}")
    assert has_element?(list, "#filtered-releases", "Blackjazz")
  end

  test "an album that stops needing work is listed as finished this week", %{conn: conn} do
    release = Repo.one!(Cantella.Catalogue.Release)
    StageCounts.count()
    assert %{finished: []} = StageCounts.get()

    # As though it had been waiting at the last count and nothing's left now.
    saved = Cantella.Settings.get("stage_counts")
    emptied = Map.merge(saved, %{"shape" => [], "tags" => [], "finishing" => []})
    finished = %{release.id => DateTime.to_iso8601(DateTime.utc_now())}
    Cantella.Settings.put("stage_counts", Map.put(emptied, "finished", finished))

    assert %{finished: [id]} = StageCounts.get()
    assert id == release.id
    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#stage-finished", "1 finished this week")
    {:ok, list, _} = live(conn, ~p"/releases?stage=finished")
    assert has_element?(list, "#filtered-releases", "Blackjazz")

    # Needing work again takes it off.
    StageCounts.count()
    assert %{finished: []} = StageCounts.get()
  end

  test "only one count waits at a time, and only an Editor can ask for one" do
    editor = Cantella.AccountsFixtures.scope_fixture(:editor)

    assert {:error, :unauthorized} =
             StageCounts.refresh(Cantella.AccountsFixtures.scope_fixture(:viewer))

    :ok = StageCounts.refresh(editor)
    :ok = StageCounts.refresh(editor)

    assert [_] = Oban.Testing.all_enqueued(repo: Repo, worker: Cantella.StageCounts.Worker)
  end
end
