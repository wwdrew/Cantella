defmodule Cantella.TagSnapshotsTest do
  use ExUnit.Case, async: true

  import Cantella.AudioFixtures

  alias Cantella.TagSnapshots
  alias Cantella.TagSnapshots.{SkeletonStore, TagSnapshot}

  @moduletag :tmp_dir

  defp snapshot!(path, format) do
    {:ok, capture} = TagSnapshots.capture(path, format)
    struct!(TagSnapshot, Map.put(capture, :kind, :baseline))
  end

  defp sha256(path), do: :crypto.hash(:sha256, File.read!(path))

  for {ext, format} <- [flac: :flac, mp3: :mp3, m4a: :m4a, ogg: :ogg, opus: :opus] do
    test "restores the exact #{ext} file after its tags are edited", %{tmp_dir: dir} do
      # Long enough for Ogg to have many audio pages, which the edit renumbers.
      path =
        audio_file!(Path.join(dir, "low.#{unquote(ext)}"),
          tags: %{title: "Low", artist: "Bowie"},
          seconds: 2
        )

      original = File.read!(path)
      snapshot = snapshot!(path, unquote(format))
      assert snapshot.file_hash == sha256(path)

      # Large enough to outgrow any padding, so the audio moves.
      edit_tags!(path, %{"title" => String.duplicate("Warszawa ", 25_000)})
      assert {:ok, edited} = TagSnapshots.capture(path, unquote(format))
      assert edited.audio_hash == snapshot.audio_hash
      refute edited.file_hash == snapshot.file_hash

      restored = Path.join(dir, "restored.#{unquote(ext)}")
      assert :ok = TagSnapshots.restore(snapshot, path, restored)
      assert File.read!(restored) == original
    end
  end

  test "restores in place, keeping the file's permissions", %{tmp_dir: dir} do
    path = audio_file!(Path.join(dir, "low.flac"), tags: %{title: "Low"})
    File.chmod!(path, 0o640)
    original = File.read!(path)
    snapshot = snapshot!(path, :flac)
    edit_tags!(path, %{"title" => "Changed"})

    assert :ok = TagSnapshots.restore(snapshot, path, path)
    assert File.read!(path) == original
    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o640
    assert File.ls!(dir) == ["low.flac"]
  end

  test "refuses when the audio no longer matches", %{tmp_dir: dir} do
    path = audio_file!(Path.join(dir, "low.mp3"))
    snapshot = snapshot!(path, :mp3)

    bin = File.read!(path)
    pos = byte_size(bin) - 10
    <<head::binary-size(pos), byte, tail::binary>> = bin
    File.write!(path, [head, Bitwise.bxor(byte, 0xFF), tail])

    dest = Path.join(dir, "restored.mp3")
    assert {:error, :audio_changed} = TagSnapshots.restore(snapshot, path, dest)
    refute File.exists?(dest)
  end

  test "stores identical skeletons once", %{tmp_dir: dir} do
    a = audio_file!(Path.join(dir, "a.flac"), tags: %{title: "Same #{System.unique_integer()}"})
    b = Path.join(dir, "b.flac")
    File.cp!(a, b)

    assert snapshot!(a, :flac).skeleton_hash == snapshot!(b, :flac).skeleton_hash
    assert File.exists?(SkeletonStore.path(snapshot!(a, :flac).skeleton_hash))
  end

  test "won't restore from a damaged skeleton", %{tmp_dir: dir} do
    path =
      audio_file!(Path.join(dir, "a.flac"), tags: %{title: "Damaged #{System.unique_integer()}"})

    snapshot = snapshot!(path, :flac)
    File.write!(SkeletonStore.path(snapshot.skeleton_hash), "oops", [:append])

    assert {:error, "Stored Tag Snapshot is damaged"} =
             TagSnapshots.restore(snapshot, path, Path.join(dir, "out.flac"))
  end

  test "says why a file can't be snapshotted", %{tmp_dir: dir} do
    path = Path.join(dir, "fake.flac")
    File.write!(path, "not audio at all")

    assert {:error, "Not a FLAC, MP3, MP4, Ogg, WAV, AIFF or WavPack file"} =
             TagSnapshots.capture(path, :flac)

    assert {:error, "Can't be read (enoent)"} =
             TagSnapshots.capture(Path.join(dir, "x.mp3"), :mp3)
  end
end
