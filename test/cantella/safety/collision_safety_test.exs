defmodule Cantella.CollisionSafetyTest do
  @moduledoc "Scans and renames keep out of each other's way."
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Catalogue, Library, Renaming}
  alias Cantella.Catalogue.Release
  alias Cantella.Library.{AudioFile, Scan}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    for {folder, album} <- [{"a", "Blackjazz"}, {"b", "Grindstone"}] do
      audio_file!(Path.join([dir, folder, "01.flac"]),
        tags: %{
          artist: "Shining",
          album_artist: "Shining",
          album: album,
          title: album,
          track: "1"
        },
        seconds: if(folder == "a", do: 0.1, else: 0.2)
      )
    end

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})
    {:ok, _} = Library.start_scan(admin, root)
    for queue <- [:scans, :inspect, :catalogue], do: Oban.drain_queue(queue: queue)

    %{admin: admin, root: root, editor: scope_fixture(:editor), dir: dir}
  end

  defp rename(editor, album, opts \\ []) do
    {:ok, release} = Catalogue.get_release(editor, Repo.get_by!(Release, title: album).id)
    {:ok, plan} = Renaming.plan(editor, release, opts)
    {:ok, rename} = Renaming.create(editor, release, plan)
    rename
  end

  test "a rename waits for a scan of its root", context do
    Repo.insert!(%Scan{
      storage_root_id: context.root.id,
      status: :running,
      started_at: DateTime.utc_now()
    })

    rename(context.editor, "Blackjazz")

    assert %{snoozed: 1} = Oban.drain_queue(queue: :tags, with_scheduled: false)
    assert File.exists?(Path.join(context.dir, "a/01.flac"))
  end

  test "a scan waits for a rename in its root", context do
    change = rename(context.editor, "Blackjazz")
    Repo.update!(Ecto.Changeset.change(change, status: :running))
    {:ok, _} = Library.start_scan(context.admin, context.root)

    assert %{snoozed: 1} = Oban.drain_queue(queue: :scans, with_scheduled: false)
  end

  test "two renames aimed at one name never overwrite", context do
    first = File.read!(Path.join(context.dir, "a/01.flac"))
    second = File.read!(Path.join(context.dir, "b/01.flac"))
    # Both planned while the name is still free.
    rename(context.editor, "Blackjazz", pattern: "Same/track")
    rename(context.editor, "Grindstone", pattern: "Same/track")

    Oban.drain_queue(queue: :tags)

    assert File.read!(Path.join(context.dir, "Same/track.flac")) == first
    assert File.read!(Path.join(context.dir, "b/01.flac")) == second

    assert Enum.sort(Repo.all(from f in AudioFile, select: f.relative_path)) ==
             ["Same/track.flac", "b/01.flac"]
  end

  test "writing tags, renaming and splitting take turns" do
    queues = Application.fetch_env!(:cantella, Oban)[:queues]
    assert queues[:tags] == 1
    assert queues[:catalogue] == 1
    assert Cantella.Tagging.TagWriteWorker.__opts__()[:queue] == :tags
    assert Cantella.Renaming.RenameWorker.__opts__()[:queue] == :tags
    assert Cantella.Splitting.Worker.__opts__()[:queue] == :tags
  end
end
