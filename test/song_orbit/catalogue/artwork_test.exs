defmodule SongOrbit.Catalogue.ArtworkTest do
  use SongOrbit.DataCase, async: true

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.Catalogue.{Artwork, Release}
  alias SongOrbit.Library

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    %{admin: admin, root: root}
  end

  defp build!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  defp image!(path, colour) do
    args = ~w(-nostdin -v error -y -f lavfi -i color=c=#{colour}:s=800x800 -frames:v 1)
    {_, 0} = System.cmd("ffmpeg", args ++ [path], stderr_to_stdout: true)
    path
  end

  defp dimensions(path) do
    args = ~w(-v error -show_entries stream=width,height -of csv=p=0)
    {out, 0} = System.cmd("ffprobe", args ++ [path])
    out |> String.trim() |> String.split(",") |> Enum.map(&String.to_integer/1)
  end

  test "uses the embedded front cover", %{admin: admin, root: root} do
    audio_file!(Path.join(root.path, "Low/01.mp3"),
      tags: %{album: "Low", artist: "Bowie"},
      cover: true
    )

    build!(admin, root)

    %Release{artwork_hash: hash} = Repo.get_by!(Release, title: "Low")
    assert hash
    assert File.exists?(Artwork.path(hash))
  end

  test "prefers a cover image beside the files, scaled to 600px", %{admin: admin, root: root} do
    audio_file!(Path.join(root.path, "Low/01.mp3"),
      tags: %{album: "Low", artist: "Bowie"},
      cover: true
    )

    image!(Path.join(root.path, "Low/Folder.JPG"), "blue")
    image!(Path.join(root.path, "Low/cover.png"), "green")
    build!(admin, root)

    %Release{artwork_hash: hash} = Repo.get_by!(Release, title: "Low")
    expected = :crypto.hash(:sha256, File.read!(Path.join(root.path, "Low/cover.png")))
    assert hash == Base.encode16(expected, case: :lower)
    assert dimensions(Artwork.path(hash)) == [600, 600]
  end

  test "a Release with no art has none", %{admin: admin, root: root} do
    audio_file!(Path.join(root.path, "Low/01.flac"), tags: %{album: "Low", artist: "Bowie"})
    build!(admin, root)

    assert %Release{artwork_hash: nil, artwork_checked_at: %DateTime{}} =
             Repo.get_by!(Release, title: "Low")
  end
end
