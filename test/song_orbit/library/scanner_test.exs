defmodule SongOrbit.Library.ScannerTest do
  use ExUnit.Case, async: true

  import SongOrbit.AudioFixtures

  alias SongOrbit.Library.Scanner

  @moduletag :tmp_dir

  test "finds supported audio, nested, by path relative to the root", %{tmp_dir: dir} do
    audio_file!(Path.join(dir, "Shining/Blackjazz/01 The Madness and the Damage Done.flac"))
    audio_file!(Path.join(dir, "Bowie/Low/01 Speed of Life.MP3"))
    audio_file!(Path.join(dir, "Bowie/Low/02 Breaking Glass.m4a"))
    File.write!(Path.join(dir, "Bowie/Low/cover.jpg"), "")

    assert {:ok, %{files: files, problems: []}} = Scanner.walk(dir)

    assert [
             %{relative_path: "Bowie/Low/01 Speed of Life.MP3", format: :mp3},
             %{relative_path: "Bowie/Low/02 Breaking Glass.m4a", format: :m4a},
             %{relative_path: "Shining/Blackjazz/01 The Madness and the Damage Done.flac"} = flac
           ] = files

    assert flac.format == :flac
    assert flac.size == File.stat!(Path.join(dir, flac.relative_path)).size
    assert %DateTime{} = flac.mtime
  end

  test "skips dotfiles such as macOS AppleDouble files", %{tmp_dir: dir} do
    audio_file!(Path.join(dir, "a.flac"))
    File.write!(Path.join(dir, "._a.flac"), "not audio")
    audio_file!(Path.join(dir, ".Trash/b.flac"))

    assert {:ok, %{files: [%{relative_path: "a.flac"}]}} = Scanner.walk(dir)
  end

  test "records unreadable folders and files as problems", %{tmp_dir: dir} do
    locked = Path.join(dir, "Locked")
    audio_file!(Path.join(locked, "a.flac"))
    secret = audio_file!(Path.join(dir, "secret.mp3"))
    File.chmod!(locked, 0o000)
    File.chmod!(secret, 0o000)
    on_exit(fn -> File.chmod(locked, 0o755) end)

    assert {:ok, %{files: [], problems: problems}} = Scanner.walk(dir)

    assert [
             %{path: "Locked", reason: "Not readable by the app", directory?: true},
             %{path: "secret.mp3", reason: "Not readable by the app", directory?: false}
           ] = problems
  end

  test "doesn't follow symbolic links", %{tmp_dir: dir} do
    audio_file!(Path.join(dir, "real/a.flac"))
    File.ln_s!(Path.join(dir, "real"), Path.join(dir, "link"))

    assert {:ok, %{files: [%{relative_path: "real/a.flac"}], problems: [problem]}} =
             Scanner.walk(dir)

    assert %{path: "link", reason: "Symbolic link, not followed"} = problem
  end

  test "fails when the root itself can't be read", %{tmp_dir: dir} do
    assert {:error, :enoent} = Scanner.walk(Path.join(dir, "missing"))
  end
end
