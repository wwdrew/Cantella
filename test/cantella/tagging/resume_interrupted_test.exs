defmodule Cantella.Tagging.ResumeInterruptedTest do
  use Cantella.DataCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.Library
  alias Cantella.Catalogue.Release
  alias Cantella.Tagging
  alias Cantella.Tagging.{BulkFields, TagChange, TagWriteWorker}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})

    for n <- [1, 2] do
      audio_file!(Path.join([dir, "a", "#{n}.flac"]),
        tags: %{artist: "Shining", album: "Blackjazz", title: "T#{n}", track: n},
        seconds: 0.1
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    release = Repo.one!(Release)
    {:ok, plan} = BulkFields.plan(admin, {:release, release.id}, :album_artist, "Shining")
    {:ok, change} = BulkFields.create(admin, {:release, release.id}, plan)
    %{change: change}
  end

  test "a write the restart cut off is queued again; one still waiting is left alone", %{
    change: change
  } do
    # Still waiting in the queue: nothing to pick up.
    set_running(change)
    assert Tagging.resume_interrupted(DateTime.utc_now()) == 0
    assert [_] = all_enqueued(worker: TagWriteWorker)

    # The restart discarded its job: it's queued again.
    Repo.delete_all(Oban.Job)
    assert Tagging.resume_interrupted(DateTime.utc_now()) == 1
    assert_enqueued(worker: TagWriteWorker, args: %{"tag_change_id" => change.id})

    # Finished changes aren't touched.
    Repo.delete_all(Oban.Job)
    Repo.update_all(TagChange, set: [status: :completed])
    assert Tagging.resume_interrupted(DateTime.utc_now()) == 0
    refute_enqueued(worker: TagWriteWorker)
  end

  defp set_running(change) do
    Repo.update_all(
      from(c in TagChange, where: c.id == ^change.id),
      set: [status: :running, updated_at: DateTime.add(DateTime.utc_now(), -60)]
    )
  end
end
