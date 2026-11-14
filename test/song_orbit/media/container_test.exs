defmodule SongOrbit.Media.ContainerTest do
  use ExUnit.Case, async: true

  import Bitwise
  import SongOrbit.AudioFixtures

  alias SongOrbit.Media.Container

  @moduletag :tmp_dir

  # Bytes of each kind, as the splitter sees them.
  defp parts(path, format) do
    {:ok, split} = Container.split(path, format)
    bin = File.read!(path)

    covered =
      Enum.reduce(split.segments, 0, fn {_, off, len}, pos ->
        assert off == pos and len > 0
        off + len
      end)

    assert covered == byte_size(bin)

    for kind <- [:meta, :audio], into: %{container: split.container} do
      {kind, for({^kind, off, len} <- split.segments, into: <<>>, do: binary_part(bin, off, len))}
    end
  end

  defp id3v2(padding) do
    s = padding
    size = <<s >>> 21 &&& 0x7F, s >>> 14 &&& 0x7F, s >>> 7 &&& 0x7F, s &&& 0x7F>>
    "ID3" <> <<4, 0, 0>> <> size <> :binary.copy(<<0>>, padding)
  end

  defp id3v1, do: "TAG" <> String.pad_trailing("Low", 125, <<0>>)

  defp lyrics3v2 do
    body = "LYRICSBEGIN" <> "IND00003110"
    body <> String.pad_leading("#{byte_size(body)}", 6, "0") <> "LYRICS200"
  end

  defp apev2 do
    items = <<5::little-32, 0::little-32, "Title", 0, "Speed">>

    fields = fn flags ->
      <<2000::little-32, byte_size(items) + 32::little-32, 1::little-32, flags::little-32, 0::64>>
    end

    "APETAGEX" <> fields.(0xA0000000) <> items <> "APETAGEX" <> fields.(0x80000000)
  end

  describe "MP3" do
    test "the audio is what's between the tags, however many there are", %{tmp_dir: dir} do
      plain = audio_file!(Path.join(dir, "plain.mp3"), tags: %{title: "Low"})
      %{audio: audio, container: :mp3} = parts(plain, :mp3)

      tagged = Path.join(dir, "tagged.mp3")
      File.write!(tagged, [id3v2(64), File.read!(plain), apev2(), lyrics3v2(), id3v1()])

      assert %{audio: ^audio, meta: meta} = parts(tagged, :mp3)
      assert String.ends_with?(meta, apev2() <> lyrics3v2() <> id3v1())
      assert String.starts_with?(meta, id3v2(64))
    end

    test "a file with no tags is all audio", %{tmp_dir: dir} do
      path = Path.join(dir, "bare.mp3")
      %{audio: audio} = parts(audio_file!(Path.join(dir, "src.mp3")), :mp3)
      File.write!(path, audio)
      assert %{audio: ^audio, meta: ""} = parts(path, :mp3)
    end
  end

  describe "FLAC" do
    test "the audio follows the last metadata block", %{tmp_dir: dir} do
      plain = audio_file!(Path.join(dir, "plain.flac"), tags: %{title: "Low"})
      %{audio: audio, meta: meta, container: :flac} = parts(plain, :flac)
      assert String.starts_with?(meta, "fLaC")

      tagged = Path.join(dir, "tagged.flac")
      File.write!(tagged, [id3v2(32), File.read!(plain), id3v1()])
      assert %{audio: ^audio, container: :flac} = parts(tagged, :flac)
    end

    test "damaged metadata is an error, not a crash", %{tmp_dir: dir} do
      path = Path.join(dir, "cut.flac")
      File.write!(path, binary_part(File.read!(audio_file!(Path.join(dir, "a.flac"))), 0, 30))
      assert {:error, "FLAC metadata is damaged"} = Container.split(path, :flac)
    end
  end

  describe "MP4" do
    test "the audio is the mdat payload, wherever moov is", %{tmp_dir: dir} do
      moov_last = audio_file!(Path.join(dir, "last.m4a"), tags: %{title: "Low"})

      moov_first =
        audio_file!(Path.join(dir, "first.m4a"),
          tags: %{title: "Low"},
          args: ~w(-movflags +faststart)
        )

      assert %{audio: audio, container: :mp4} = parts(moov_last, :m4a)
      assert %{audio: ^audio} = parts(moov_first, :m4a)

      atoms = fn path -> path |> File.read!() |> top_level() end

      assert Enum.find_index(atoms.(moov_first), &(&1 == "moov")) <
               Enum.find_index(atoms.(moov_first), &(&1 == "mdat"))

      assert Enum.find_index(atoms.(moov_last), &(&1 == "moov")) >
               Enum.find_index(atoms.(moov_last), &(&1 == "mdat"))
    end

    test "an atom running past the end is an error", %{tmp_dir: dir} do
      path = Path.join(dir, "cut.m4a")
      bin = File.read!(audio_file!(Path.join(dir, "a.m4a")))
      File.write!(path, binary_part(bin, 0, byte_size(bin) - 10))
      assert {:error, "MP4 atoms are damaged"} = Container.split(path, :m4a)
    end
  end

  test "names what it can't split", %{tmp_dir: dir} do
    path = Path.join(dir, "fake.flac")
    File.write!(path, "not audio at all")
    assert {:error, "Not a FLAC, MP3 or MP4 file"} = Container.split(path, :flac)

    assert {:error, "Can't be opened (enoent)"} =
             Container.split(Path.join(dir, "nope.mp3"), :mp3)
  end

  defp top_level(<<len::32, type::binary-4, _::binary>> = bin)
       when len >= 8 and len <= byte_size(bin),
       do: [type | top_level(binary_part(bin, len, byte_size(bin) - len))]

  defp top_level(_), do: []
end
