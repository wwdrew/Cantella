defmodule Cantella.DuplicateIssuesTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Issues, Library}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})
    %{admin: admin, root: root, dir: dir}
  end

  defp release_of(%{admin: admin, root: root, dir: dir}, files) do
    for {path, seconds} <- files do
      audio_file!(Path.join(dir, path),
        tags: %{artist: "Overkill", album: "Horrorscope", title: "Coma", track: 1},
        seconds: seconds
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Repo.one!(Release)
  end

  defp duplicates(context, release) do
    {:ok, entries} = Issues.by_release(context.admin, [release.id])

    entries
    |> Enum.flat_map(& &1.problems)
    |> Enum.find_value(0, &(&1.kind == :duplicates && &1.count))
  end

  test "the same track twice in one format is raised on the album", context do
    release = release_of(context, [{"Horrorscope/1.flac", 0.1}, {"Horrorscope/1 copy.flac", 0.2}])
    assert duplicates(context, release) == 2
  end

  test "another format isn't a duplicate", context do
    release = release_of(context, [{"Horrorscope/1.flac", 0.1}, {"Horrorscope/1.mp3", 0.2}])
    assert duplicates(context, release) == 0
  end
end
