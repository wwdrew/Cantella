defmodule Cantella.BackupVerifyTest do
  # The data folder is app-wide.
  use Cantella.DataCase, async: false

  alias Cantella.Backup.Verify
  alias Cantella.TagSnapshots.SkeletonStore

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    old = Application.fetch_env!(:cantella, :data_dir)
    Application.put_env(:cantella, :data_dir, dir)
    on_exit(fn -> Application.put_env(:cantella, :data_dir, old) end)

    {:ok, hash, size} = SkeletonStore.put([{:meta, "fLaC header"}, {:audio, 1000}])
    %{hash: hash, size: size}
  end

  test "a skeleton that is there, whole and the right size passes", %{hash: hash, size: size} do
    assert [] = Verify.check_skeletons([{hash, size}, {hash, size}])

    assert %{snapshots: 2, skeletons: 1, problem_count: 0} =
             Verify.report(5, 2, [{hash, size}, {hash, size}])
  end

  test "a missing skeleton is reported", %{hash: hash, size: size} do
    File.rm!(SkeletonStore.path(hash))
    assert [problem] = Verify.check_skeletons([{hash, size}])
    assert problem =~ "has no stored skeleton"
  end

  test "a skeleton of the wrong size or with damaged bytes is reported", %{hash: hash, size: size} do
    assert [wrong] = Verify.check_skeletons([{hash, size + 1}])
    assert wrong =~ "bytes, not"

    File.write!(SkeletonStore.path(hash), String.duplicate("x", size))
    assert [damaged] = Verify.check_skeletons([{hash, size}])
    assert damaged =~ "damaged"
  end

  test "a missing data folder is explained once, not per snapshot", %{hash: hash, size: size} do
    File.rm_rf!(SkeletonStore.root())

    assert %{problem_count: 1, problems: [why]} =
             Verify.report(1, 3, [
               {hash, size},
               {:crypto.hash(:sha256, "b"), 9},
               {:crypto.hash(:sha256, "c"), 9}
             ])

    assert why =~ "Restore the data volume"
  end

  test "the list of problems is capped but the count is exact" do
    rows = for n <- 1..30, do: {:crypto.hash(:sha256, "#{n}"), 10}
    assert %{problem_count: 30, problems: problems} = Verify.report(0, 30, rows)
    assert length(problems) == 20
  end

  test "a file that isn't a backup is refused before anything is made", %{tmp_dir: dir} do
    assert {:error, message} = Verify.run(Path.join(dir, "nope.dump"))
    assert message =~ "Can't read"
    File.write!(Path.join(dir, "empty.dump"), "")
    assert {:error, message} = Verify.run(Path.join(dir, "empty.dump"))
    assert message =~ "isn't a backup file"
  end
end
