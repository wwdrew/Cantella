defmodule Cantella.Media.MutagenTest do
  use ExUnit.Case, async: true

  import Cantella.AudioFixtures

  alias Cantella.Media.Mutagen

  @moduletag :tmp_dir

  setup do
    %{reader: start_supervised!({Mutagen, name: nil})}
  end

  test "reads tags in each format, keyed as mutagen reports them", %{reader: reader, tmp_dir: dir} do
    tags = %{title: "Speed of Life", artist: "David Bowie"}

    flac = audio_file!(Path.join(dir, "a.flac"), tags: tags)
    mp3 = audio_file!(Path.join(dir, "a.mp3"), tags: tags)
    m4a = audio_file!(Path.join(dir, "a.m4a"), tags: tags)
    wv = audio_file!(Path.join(dir, "a.wv"), tags: tags)

    # ffmpeg writes Vorbis keys in lower case; they're kept as written.
    assert {:ok, %{tag_format: "Vorbis comments", tags: %{"title" => ["Speed of Life"]}}} =
             Mutagen.read(reader, flac)

    assert {:ok,
            %{
              tag_format: "ID3v2.4",
              tags: %{"TIT2" => ["Speed of Life"], "TPE1" => ["David Bowie"]}
            }} =
             Mutagen.read(reader, mp3)

    assert {:ok, %{tag_format: "MP4", tags: %{"©nam" => ["Speed of Life"]}}} =
             Mutagen.read(reader, m4a)

    # WavPack / APEv2: ffmpeg also lowercases; a write uses Picard's Title Case.
    assert {:ok, %{tag_format: "APEv2", tags: %{"title" => ["Speed of Life"]}}} =
             Mutagen.read(reader, wv)

    :ok = Mutagen.write(reader, wv, "ape", %{"Title" => ["Heroes"]}, ["title"])

    assert {:ok, %{tag_format: "APEv2", tags: %{"Title" => ["Heroes"]}}} =
             Mutagen.read(reader, wv)
  end

  test "summarises pictures instead of returning their bytes", %{reader: reader, tmp_dir: dir} do
    mp3 = audio_file!(Path.join(dir, "a.mp3"), tags: %{title: "Low"}, cover: true)

    assert {:ok,
            %{pictures: [%{"type" => "Front cover", "mime" => "image/png", "size" => size}]} =
              result} =
             Mutagen.read(reader, mp3)

    assert size > 0
    refute Enum.any?(Map.keys(result.tags), &String.starts_with?(&1, "APIC"))
  end

  for ext <- ["ogg", "opus"] do
    test "#{ext}: reads Vorbis comments and the cover kept in them", %{
      reader: reader,
      tmp_dir: dir
    } do
      path = audio_file!(Path.join(dir, "a.#{unquote(ext)}"), tags: %{title: "Low"})
      png = cover_png!(Path.join(dir, "cover.png"))
      embed_ogg_cover!(path, png)

      assert {:ok,
              %{
                tag_format: "Vorbis comments",
                tags: tags,
                pictures: [%{"type" => "Front cover", "mime" => "image/png"}]
              }} = Mutagen.read(reader, path)

      assert tags["title"] == ["Low"]
      refute Enum.any?(Map.keys(tags), &(String.downcase(&1) == "metadata_block_picture"))
      assert {:ok, %{mime: "image/png", data: ^png}} = Mutagen.front_cover(reader, path)
    end
  end

  test "writes the MusicBrainz recording ID to MP3 as Picard does, in a UFID frame", %{
    reader: reader,
    tmp_dir: dir
  } do
    path = audio_file!(Path.join(dir, "a.mp3"))
    mbid = "4f6d1f6a-0000-4000-8000-000000000001"
    :ok = Mutagen.write(reader, path, "id3", %{"UFID:http://musicbrainz.org" => [mbid]}, [])
    {:ok, %{tags: tags}} = Mutagen.read(reader, path)
    assert tags["UFID:http://musicbrainz.org"] == [mbid]
    assert Cantella.Catalogue.TagFields.extract(tags).recording_mbid == mbid
  end

  test "reports files it can't read without dying", %{reader: reader, tmp_dir: dir} do
    garbage = Path.join(dir, "garbage.flac")
    File.write!(garbage, "not audio at all")

    assert {:error, _} = Mutagen.read(reader, garbage)

    assert {:error, "[Errno 2] No such file" <> _} =
             Mutagen.read(reader, Path.join(dir, "nope.mp3"))

    assert {:ok, "1.48.1"} = Mutagen.version(reader)
  end

  test "restarts Python if it crashes", %{reader: reader} do
    assert {:ok, _} = Mutagen.version(reader)
    {:os_pid, os_pid} = Port.info(:sys.get_state(reader).port, :os_pid)
    System.cmd("kill", ["-9", to_string(os_pid)])
    wait_until(fn -> :sys.get_state(reader).port == nil end)

    assert {:ok, _} = Mutagen.version(reader)
  end

  defp wait_until(fun, attempts \\ 100) do
    cond do
      fun.() -> :ok
      attempts == 0 -> flunk("condition never became true")
      true -> Process.sleep(10) && wait_until(fun, attempts - 1)
    end
  end

  test "gives up on a request that takes too long" do
    reader = start_supervised!({Mutagen, name: nil, timeout: 0}, id: :impatient)
    assert {:error, "Timed out reading tags"} = Mutagen.version(reader)
  end

  defp cover_png!(path) do
    args = ~w(-nostdin -v error -y -f lavfi -i color=c=red:s=16x16 -frames:v 1)
    {_, 0} = System.cmd("ffmpeg", args ++ [path], stderr_to_stdout: true)
    File.read!(path)
  end

  # Ogg keeps pictures as a base64 FLAC picture block in a Vorbis comment.
  defp embed_ogg_cover!(path, png) do
    script = """
    import base64, sys, mutagen
    from mutagen.flac import Picture
    f = mutagen.File(sys.argv[1])
    p = Picture()
    p.type, p.mime = 3, "image/png"
    p.data = open(sys.argv[2], "rb").read()
    f["metadata_block_picture"] = [base64.b64encode(p.write()).decode("ascii")]
    f.save()
    """

    cover = path <> ".png"
    File.write!(cover, png)
    python = Application.fetch_env!(:cantella, :python)
    {_, 0} = System.cmd(python, ["-I", "-c", script, path, cover], stderr_to_stdout: true)
  end
end
