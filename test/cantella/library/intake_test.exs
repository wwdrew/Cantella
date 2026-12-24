defmodule Cantella.Library.IntakeTest do
  # Storage Roots and import settings are shared: run alone.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures

  alias Cantella.Library
  alias Cantella.Library.Intake

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    [masters, lossy] = for name <- ["masters", "lossy"], do: Path.join(dir, name)
    Enum.each([masters, lossy], &File.mkdir_p!/1)

    {:ok, m} = Library.create_storage_root(admin, %{name: "Masters", path: masters})
    {:ok, l} = Library.create_storage_root(admin, %{name: "Lossy", path: lossy})
    {:ok, _} = Library.change_holds(admin, m, %{holds: "lossless"})
    {:ok, _} = Library.change_holds(admin, l, %{holds: "lossy"})

    upload = Path.join(dir, "upload.bin")
    File.write!(upload, "audio")
    %{admin: admin, masters: masters, lossy: lossy, upload: upload}
  end

  test "a lossless file goes to the root that holds lossless, a lossy one to the other", c do
    assert {:ok, %{kind: "lossless", path: flac}} = Intake.keep(c.admin, c.upload, "01 Song.flac")
    assert {:ok, %{kind: "lossy", path: mp3}} = Intake.keep(c.admin, c.upload, "02 Song.mp3")

    assert flac == Path.join([c.masters, "Incoming", "01 Song.flac"])
    assert mp3 == Path.join([c.lossy, "Incoming", "02 Song.mp3"])
    assert File.read!(flac) == "audio"
  end

  test "nothing is overwritten and no half-written file is left behind", c do
    {:ok, %{path: first}} = Intake.keep(c.admin, c.upload, "a.flac")
    {:ok, %{path: second}} = Intake.keep(c.admin, c.upload, "a.flac")

    assert Path.basename(first) == "a.flac"
    assert Path.basename(second) == "a (2).flac"
    assert File.ls!(Path.join(c.masters, "Incoming")) |> Enum.sort() == ["a (2).flac", "a.flac"]
  end

  test "only the file's own name is used, whatever path the browser sent", c do
    assert {:ok, %{path: path}} = Intake.keep(c.admin, c.upload, "../../etc/evil\\..\\x.flac")
    assert path == Path.join([c.masters, "Incoming", "x.flac"])
  end

  test "files Cantella doesn't manage, and hidden ones, are refused", c do
    assert {:error, _} = Intake.keep(c.admin, c.upload, "notes.txt")
    assert {:error, _} = Intake.keep(c.admin, c.upload, "._01.flac")
    refute File.exists?(Path.join(c.masters, "Incoming"))
  end

  test "with no root for the kind, it says so and keeps nothing", c do
    File.rm_rf!(c.lossy)
    assert {:error, text} = Intake.keep(c.admin, c.upload, "a.mp3")
    assert text =~ "No Storage Root takes lossy"
  end

  test "a viewer can't bring files in", c do
    viewer = scope_fixture(:viewer)
    assert {:error, :unauthorized} = Intake.keep(viewer, c.upload, "a.flac")
  end

  describe "leaving files out" do
    test "lossy files can be left out, and lossless ones stay", c do
      assert {:skipped, "lossy"} = Intake.keep(c.admin, c.upload, "02 Song.mp3", skip: [:lossy])
      refute File.exists?(Path.join(c.lossy, "Incoming"))

      assert {:ok, %{kind: "lossless"}} =
               Intake.keep(c.admin, c.upload, "01 Song.flac", skip: [:lossy])

      assert {:ok, %{kind: "lossy"}} = Intake.keep(c.admin, c.upload, "02 Song.mp3", skip: [])
    end

    test "a file name that says vinyl is left out", c do
      assert {:skipped, why} =
               Intake.keep(c.admin, c.upload, "Abbey Road LP side A.flac", skip: [:vinyl])

      assert why =~ "vinyl"
      assert {:ok, _} = Intake.keep(c.admin, c.upload, "Abbey Road LP side A.flac", skip: [])
    end

    test "a media tag that says vinyl is left out, a CD's is not", c do
      vinyl =
        Cantella.AudioFixtures.audio_file!(Path.join(c.masters, "v.flac"),
          tags: %{media: "12\" Vinyl"}
        )

      cd =
        Cantella.AudioFixtures.audio_file!(Path.join(c.masters, "cd.flac"), tags: %{media: "CD"})

      assert {:skipped, why} = Intake.keep(c.admin, vinyl, "01 Track.flac", skip: [:vinyl])
      assert why =~ "tags give the media as 12\" Vinyl"
      assert {:ok, _} = Intake.keep(c.admin, cd, "01 Track.flac", skip: [:vinyl])
    end

    test "names alone settle what can be settled before uploading" do
      assert Intake.precheck("a.mp3", [:lossy]) == "lossy (mp3)"
      assert Intake.precheck("a.mp3", []) == nil
      assert Intake.precheck("a.flac", [:lossy]) == nil
      # An .m4a may be lossless ALAC: judged once uploaded.
      assert Intake.precheck("a.m4a", [:lossy]) == nil
      assert Intake.precheck("Vinyl rip - track 1.flac", [:vinyl]) =~ "vinyl"
      assert Intake.precheck("Vinyl rip - track 1.flac", [:lossy]) == nil
    end
  end
end
