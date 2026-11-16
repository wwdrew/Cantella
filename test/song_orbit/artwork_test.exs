defmodule SongOrbit.ArtworkTest do
  use SongOrbit.DataCase, async: true

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Artwork, Library}
  alias SongOrbit.Artwork.Image
  alias SongOrbit.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    art = Path.join(dir, ".art")

    # Albums like those in a real library, each with two tracks.
    albums = %{
      # A folder image only, and small.
      "Cowboys" => fn folder -> image!(Path.join(folder, "Cover.jpg"), "testsrc", 600) end,
      # The same picture in the folder and embedded, at different sizes.
      "Dirty Bomb" => fn folder ->
        image!(Path.join(folder, "Cover.jpg"), "smptebars", 1400)
        {:embed, image!(Path.join(art, "dirty.png"), "smptebars", 1000), 3}
      end,
      # Embedded only, and marked "Other".
      "Shut Up" => fn _folder ->
        {:embed, image!(Path.join(art, "shut.png"), "testsrc", 1200), 0}
      end,
      # Nothing at all.
      "Spawn" => fn _folder -> nil end,
      # The folder and the files show different pictures.
      "Mixed" => fn folder ->
        image!(Path.join(folder, "folder.png"), "testsrc", 1200)
        {:embed, image!(Path.join(art, "mixed.png"), "mandelbrot", 1200), 3}
      end
    }

    for {album, make} <- albums do
      folder = Path.join(dir, album)

      paths =
        for n <- [1, 2] do
          audio_file!(Path.join(folder, "#{n}.flac"),
            tags: %{
              "album" => album,
              "album_artist" => "A",
              "title" => "T#{n}",
              "track" => "#{n}"
            },
            seconds: n / 10
          )
        end

      case make.(folder) do
        {:embed, image, type} -> Enum.each(paths, &embed_picture!(&1, image, type))
        _ -> :ok
      end
    end

    scan!(admin, root)
    %{admin: admin, root: root, dir: dir}
  end

  defp scan!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :artwork)
  end

  defp row(title), do: Enum.find(Artwork.list(), &(&1.release.title == title))

  test "each Release's problems and warnings, judged per folder" do
    assert %{problems: ["folder_only"], warnings: ["small"]} = row("Cowboys")
    assert %{problems: ["embedded_only", "not_front"], warnings: []} = row("Shut Up")
    assert %{problems: ["no_artwork"], warnings: []} = row("Spawn")
    assert %{problems: ["disagrees"], warnings: []} = row("Mixed")
    # The same picture at 1400 and 1000 pixels agrees, and isn't small.
    refute row("Dirty Bomb")

    assert %{folders: [%{"images" => [%{"name" => "Cover.jpg", "width" => 600}], "bare" => 2}]} =
             row("Cowboys").check

    assert %{count: 4} = Artwork.attention(scope_fixture(:editor))
    assert %{count: 0} = Artwork.attention(scope_fixture(:viewer))
  end

  test "the same picture at another size is recognised; a different one isn't", %{dir: dir} do
    measure = fn name, pattern, size ->
      Image.measure(File.read!(image!(Path.join(dir, name), pattern, size)))
    end

    big = measure.("a.jpg", "smptebars", 1200)
    assert Image.same_picture?(big, measure.("b.png", "smptebars", 500))
    refute Image.same_picture?(big, measure.("c.jpg", "mandelbrot", 1200))
    assert %Image{width: 1200, height: 1200} = big
  end

  test "Keep mine silences a Release until its art changes", %{dir: dir} do
    editor = scope_fixture(:editor)
    cowboys = Repo.get_by!(Release, title: "Cowboys")

    assert {:error, :unauthorized} = Artwork.keep(scope_fixture(:viewer), cowboys.id)
    :ok = Artwork.keep(editor, cowboys.id)
    refute row("Cowboys")
    assert [%{release: %{title: "Cowboys"}, kept: true}] = Artwork.list("kept")

    # Another tool replaces the cover: the sweep notices, and it's back.
    image!(Path.join([dir, "Cowboys", "Cover.jpg"]), "mandelbrot", 800)
    File.touch!(Path.join([dir, "Cowboys", "Cover.jpg"]), System.os_time(:second) + 5)
    Artwork.perform(%{"task" => "sweep"})
    Oban.drain_queue(queue: :artwork)

    assert %{problems: ["folder_only"], warnings: ["small"], kept: false} = row("Cowboys")
  end

  test "Small follows the setting, and filters narrow the list", %{admin: admin} do
    assert {:error, :unauthorized} = Artwork.set_min_size(scope_fixture(:editor), 500)
    :ok = Artwork.set_min_size(admin, 500)
    assert %{warnings: []} = row("Cowboys")

    assert ["Shut Up"] = Enum.map(Artwork.list("not_front"), & &1.release.title)
    assert [] = Artwork.list("small")
    assert %{"no_artwork" => 1, "disagrees" => 1, "small" => 0} = Artwork.counts()
  end
end
