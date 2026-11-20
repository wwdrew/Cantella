defmodule Cantella.Media.MutagenPicturesTest do
  use ExUnit.Case, async: true

  import Cantella.AudioFixtures

  alias Cantella.Media.Mutagen

  @moduletag :tmp_dir

  for ext <- ~w(.flac .mp3 .m4a .ogg .opus .wav .aiff .wv) do
    test "replaces the pictures of a #{ext} file, and lists them back", %{tmp_dir: dir} do
      audio = audio_file!(Path.join(dir, "a#{unquote(ext)}"))
      front = image!(Path.join(dir, "front.jpg"), "testsrc", 64)
      back = image!(Path.join(dir, "back.png"), "smptebars", 32)

      wanted =
        [{3, "image/jpeg", front}, {4, "image/png", back}]
        |> Enum.map(fn {type, mime, file} ->
          %{"type" => type, "mime" => mime, "description" => "", "file" => file}
        end)

      tag_format =
        case unquote(ext) do
          ext when ext in [".mp3", ".wav", ".aiff"] -> "id3"
          ".m4a" -> "mp4"
          ".wv" -> "ape"
          _ -> "vorbis"
        end

      :ok = Mutagen.write(Mutagen, audio, tag_format, %{}, [], wanted)

      {:ok, pictures} = Mutagen.pictures(audio)
      assert Enum.map(pictures, & &1.data) == [File.read!(front), File.read!(back)]

      # MP4 covers have no types.
      if unquote(ext) != ".m4a", do: assert(Enum.map(pictures, & &1.type) == [3, 4])

      :ok = Mutagen.write(Mutagen, audio, tag_format, %{}, [], [])
      assert {:ok, []} = Mutagen.pictures(audio)
    end
  end
end
