defmodule Cantella.HostileInputTest do
  @moduledoc "Tags and file names can't send a file outside its Storage Root (#202)."
  use ExUnit.Case, async: true

  alias Cantella.Library.RootMoves
  alias Cantella.Naming

  @moduletag :tmp_dir

  test "tags naming other folders stay inside the root" do
    vars = %{
      "albumartist" => "..",
      "artist" => "../../etc",
      "album" => "/etc",
      "title" => "../../passwd",
      "tracknumber" => "1"
    }

    for pattern <- [Naming.default_pattern(), "%albumartist%/%album%/%title%", "../%title%"] do
      case Naming.path(pattern, vars, ".flac") do
        {:ok, path} ->
          assert Path.type(path) == :relative
          refute ".." in Path.split(path)
          assert Path.expand(path, "/root") |> String.starts_with?("/root/")

        {:error, _} ->
          :ok
      end
    end
  end

  test "a scan follows no symbolic link out of the root", %{tmp_dir: dir} do
    root = Path.join(dir, "root")
    outside = Path.join(dir, "outside")
    Enum.each([root, outside], &File.mkdir_p!/1)
    File.write!(Path.join(outside, "secret.flac"), "x")
    File.ln_s!(outside, Path.join(root, "folder"))
    File.ln_s!(Path.join(outside, "secret.flac"), Path.join(root, "song.flac"))

    assert {:ok, %{files: [], problems: problems}} = Cantella.Library.Scanner.walk(root)
    assert length(problems) == 2
  end

  test "capitals in extensions are read, and .wvc files are left alone", %{tmp_dir: root} do
    for name <- ["a.FLAC", "b.Mp3", "c.wv", "c.wvc"], do: File.write!(Path.join(root, name), "x")

    assert {:ok, %{files: files, problems: []}} = Cantella.Library.Scanner.walk(root)
    assert Enum.map(files, & &1.relative_path) == ["a.FLAC", "b.Mp3", "c.wv"]
  end

  test "emoji, right-to-left and combining characters are kept, and fit a name's limit" do
    title = "🎸 שלום e\u0301" <> String.duplicate("é🎸", 200)

    assert {:ok, path} = Naming.path("%title%", %{"title" => title}, ".flac")
    assert String.valid?(path)
    assert byte_size(path) <= 255
    assert path =~ "🎸 שלום"
  end

  test "a file is never put over one already there", %{tmp_dir: dir} do
    part = Path.join(dir, "a.part")
    dest = Path.join(dir, "a.flac")
    File.write!(part, "new")
    File.write!(dest, "mine")

    assert RootMoves.put_in_place(part, dest) == {:error, :eexist}
    assert File.read!(dest) == "mine"
  end

  test "a playlist or concat script renamed .flac is never followed to other files", %{
    tmp_dir: dir
  } do
    secret = Path.join(dir, "secret.txt")
    File.write!(secret, "SECRET")

    playlist = Path.join(dir, "hls.flac")

    File.write!(
      playlist,
      "#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:1,\nfile://#{secret}\n#EXT-X-ENDLIST\n"
    )

    concat = Path.join(dir, "concat.flac")
    File.write!(concat, "ffconcat version 1.0\nfile #{secret}\n")

    for path <- [playlist, concat] do
      assert {:error, _} = Cantella.Media.FFprobe.probe(path)
    end
  end
end
