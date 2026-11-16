defmodule SongOrbit.AcoustID.FpcalcTest do
  use ExUnit.Case, async: true

  import SongOrbit.AudioFixtures

  alias SongOrbit.AcoustID.Fpcalc

  @moduletag :tmp_dir

  if System.find_executable("fpcalc") do
    test "fingerprints a file on this machine", %{tmp_dir: dir} do
      path = audio_file!(Path.join(dir, "a.flac"), seconds: 3)
      assert {:ok, %{duration: 3, fingerprint: fingerprint}} = Fpcalc.fingerprint(path)
      assert is_binary(fingerprint) and fingerprint != ""
    end
  end

  test "says why when there's nothing to fingerprint", %{tmp_dir: dir} do
    assert {:error, reason} = Fpcalc.fingerprint(Path.join(dir, "missing.flac"))
    assert is_binary(reason)
  end
end
