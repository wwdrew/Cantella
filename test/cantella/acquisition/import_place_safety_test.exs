defmodule Cantella.Acquisition.ImportPlaceSafetyTest do
  @moduledoc """
  What importing a download will and won't put into the library (#202).

  The folder walk already skips symlinks (see `ImportSafetyTest`). These tests
  cover the step after it: a file that was a plain file when it was listed but
  isn't any more, a library folder that is itself a link, and tags that name
  somewhere else.
  """
  use Cantella.DataCase, async: false

  import Cantella.AcquisitionFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Acquisition.Download
  alias Cantella.Acquisition.Import.Place

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp} do
    stub_acquisition()
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)

    music = Path.join(tmp, "music")
    outside = Path.join(tmp, "outside")
    folder = Path.join(tmp, "downloads/Artist - Album [FLAC]")
    Enum.each([music, outside, folder], &File.mkdir_p!/1)

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: music})

    %{
      admin: admin,
      root: root,
      music: music,
      outside: outside,
      folder: folder,
      client: qbittorrent_fixture(Path.join(tmp, "downloads"))
    }
  end

  defp download(ctx, files, protocol \\ "torrent") do
    Repo.insert!(%Download{
      download_client_id: ctx.client.id,
      client_ref: "abc",
      title: "Artist - Album [FLAC]",
      protocol: protocol,
      status: :downloading,
      local_path: ctx.folder,
      files: files
    })
  end

  defp file(path, tags \\ %{}) do
    %{
      "path" => path,
      "format" => "flac",
      "tags" =>
        Map.merge(
          %{
            "artist" => "Artist",
            "album" => "Album",
            "title" => Path.basename(path, ".flac"),
            "track" => 1
          },
          tags
        )
    }
  end

  defp tree(dir) do
    dir |> Path.join("**/*") |> Path.wildcard(match_dot: true) |> Enum.filter(&File.regular?/1)
  end

  test "a plain file is placed inside the Storage Root", ctx do
    path = Path.join(ctx.folder, "01 One.flac")
    File.write!(path, "audio")

    placed = Place.place(download(ctx, [file(path)]), :as_is)

    assert placed.status == :importing
    assert [placed_file] = tree(ctx.music)
    assert File.read!(placed_file) == "audio"
    assert tree(ctx.outside) == []
  end

  test "an extra already in the folder is left alone and the audio still comes in", ctx do
    path = Path.join(ctx.folder, "01 One.flac")
    File.write!(path, "audio")
    File.write!(Path.join(ctx.folder, "cover.jpg"), "new cover")
    download = download(ctx, [file(path)])

    # An earlier import left its own cover in the folder; its audio is gone.
    assert Place.place(download, :as_is).status == :importing
    [audio] = for f <- tree(ctx.music), String.ends_with?(f, ".flac"), do: f
    cover = Path.join(Path.dirname(audio), "cover.jpg")
    File.write!(cover, "the first cover")
    File.rm!(audio)

    assert Place.place(download, :as_is).status == :importing
    assert File.read!(cover) == "the first cover"
    assert File.exists?(audio)
  end

  test "a file that has become a symlink is refused, and nothing is copied", ctx do
    secret = Path.join(ctx.outside, "passwd")
    File.write!(secret, "root:x:0:0")

    good = Path.join(ctx.folder, "01 One.flac")
    swapped = Path.join(ctx.folder, "02 Two.flac")
    File.write!(good, "audio")
    File.ln_s!(secret, swapped)

    waiting = Place.place(download(ctx, [file(good), file(swapped, %{"track" => 2})]), :as_is)

    assert waiting.status == :waiting
    assert Enum.any?(waiting.problems, &(&1 =~ "02 Two.flac"))
    assert tree(ctx.music) == [], "nothing is placed when any file is refused"
    assert File.read!(secret) == "root:x:0:0"
  end

  test "a file that has become a symlink isn't moved into the library either", ctx do
    secret = Path.join(ctx.outside, "passwd")
    File.write!(secret, "root:x:0:0")
    swapped = Path.join(ctx.folder, "01 One.flac")
    File.ln_s!(secret, swapped)

    waiting = Place.place(download(ctx, [file(swapped)], "usenet"), :as_is)

    assert waiting.status == :waiting

    assert {:ok, %File.Stat{type: :symlink}} = File.lstat(swapped),
           "the link is left where it was"

    assert tree(ctx.music) == []
    assert Path.wildcard(Path.join(ctx.music, "**/*"), match_dot: true) |> Enum.all?(&File.dir?/1)
  end

  test "a library folder that is itself a link is never written through", ctx do
    File.ln_s!(ctx.outside, Path.join(ctx.music, "Artist"))
    path = Path.join(ctx.folder, "01 One.flac")
    File.write!(path, "audio")

    waiting = Place.place(download(ctx, [file(path)]), :as_is)

    assert waiting.status == :waiting
    assert Enum.any?(waiting.problems, &(&1 =~ "link"))
    assert tree(ctx.outside) == [], "nothing lands outside the Storage Root"
  end

  test "tags that name other folders place the file inside the Storage Root", ctx do
    path = Path.join(ctx.folder, "01 One.flac")
    File.write!(path, "audio")

    hostile = %{"artist" => "../../outside", "album" => "/etc", "title" => "../../../passwd"}
    placed = Place.place(download(ctx, [file(path, hostile)]), :as_is)

    assert placed.status == :importing
    assert [placed_file] = tree(ctx.music)
    assert String.starts_with?(placed_file, ctx.music <> "/")
    assert tree(ctx.outside) == []
  end
end
