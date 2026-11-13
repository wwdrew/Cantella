defmodule SongOrbit.Library.StorageCheckTest do
  use ExUnit.Case, async: true

  alias SongOrbit.Library.StorageCheck

  @moduletag :tmp_dir

  test "a writable directory is ok and the probe file is cleaned up", %{tmp_dir: dir} do
    assert %{status: :ok} = StorageCheck.check(dir)
    assert File.ls!(dir) == []
  end

  test "a read-only directory is flagged, not rejected", %{tmp_dir: dir} do
    File.chmod!(dir, 0o555)
    on_exit(fn -> File.chmod(dir, 0o755) end)

    assert %{status: :read_only, reason: reason} = StorageCheck.check(dir)
    assert reason =~ "Not writable"
  end

  test "missing paths and files are unavailable", %{tmp_dir: dir} do
    assert %{status: :unavailable, reason: "Doesn't exist"} =
             StorageCheck.check(Path.join(dir, "nope"))

    file = Path.join(dir, "a.flac")
    File.write!(file, "")
    assert %{status: :unavailable, reason: "Not a directory"} = StorageCheck.check(file)
  end
end
