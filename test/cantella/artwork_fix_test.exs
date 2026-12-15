defmodule Cantella.ArtworkFixTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Artwork, Library}
  alias Cantella.Artwork.{Fix, Image, Pictures}
  alias Cantella.Catalogue.Release
  alias Cantella.Tagging.Revert

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    art = Path.join(dir, ".art")

    albums = [
      # A large folder image only: embedded shrunk, per format.
      {"Cowboys", ".flac",
       fn folder -> image!(Path.join(folder, "Cover.jpg"), "testsrc", 1200) end},
      # Embedded only, marked "Other": re-marked, and written out exactly.
      {"Shut Up", ".mp3",
       fn _ -> {:embed, image!(Path.join(art, "shut.png"), "smptebars", 800), 0} end},
      # The folder's cover and the files' disagree.
      {"Mixed", ".flac",
       fn folder ->
         image!(Path.join(folder, "Cover.jpg"), "mandelbrot", 800)
         {:embed, image!(Path.join(art, "mixed.png"), "smptebars", 900), 3}
       end}
    ]

    for {album, ext, make} <- albums do
      folder = Path.join(dir, album)

      paths =
        for n <- [1, 2] do
          audio_file!(Path.join(folder, "#{n}#{ext}"),
            tags: %{
              "album" => album,
              "album_artist" => "A",
              "title" => "T#{n}",
              "track" => "#{n}"
            },
            seconds: n / 10
          )
        end

      with {:embed, image, type} <- make.(folder),
           do: Enum.each(paths, &embed_picture!(&1, image, type))
    end

    {:ok, _} = Library.start_scan(admin, root)
    drain()
    %{editor: scope_fixture(:editor), dir: dir}
  end

  defp drain do
    for queue <- [:scans, :inspect, :catalogue, :artwork, :tags, :catalogue, :artwork],
        do: Oban.drain_queue(queue: queue)
  end

  defp release(title), do: Repo.get_by!(Release, title: title)
  defp row(title), do: Enum.find(Artwork.list(), &(&1.release.title == title))
  defp problems(title), do: (row(title) || %{problems: []}).problems

  defp pictures(path) do
    {:ok, pictures} = Pictures.of(path)
    pictures
  end

  test "a folder image is embedded in every file, shrunk for its format", %{
    editor: editor,
    dir: dir
  } do
    cowboys = release("Cowboys")
    {:ok, plan} = Fix.plan(editor, cowboys.id)
    assert plan.folder == []
    assert [%{fields: %{front_cover: {nil, "Front cover 1000×1000"}}}, _] = plan.files

    {:ok, _change} = Fix.start(editor, cowboys.id)
    drain()

    for n <- [1, 2] do
      assert [%{"type" => 3, "mime" => "image/jpeg"}] =
               pictures(Path.join([dir, "Cowboys", "#{n}.flac"]))
    end

    assert problems("Cowboys") == []
    # The folder image is untouched.
    assert %Image{width: 1200} =
             Image.measure(File.read!(Path.join([dir, "Cowboys", "Cover.jpg"])))
  end

  test "a big cover is shrunk for embedding once, then remembered", %{dir: dir} do
    big = File.read!(image!(Path.join(dir, ".art/big.jpg"), "testsrc", 2400))
    sha = Artwork.Store.put(big)

    small = Artwork.Store.embeddable(sha, 600)
    assert small != sha
    assert %Image{width: 600} = Image.measure(File.read!(Artwork.Store.path(small)))
    assert File.read!(Artwork.Store.path(sha) <> ".600") == small

    # Asked again, it's the same copy, without shrinking the original again.
    File.rm!(Artwork.Store.path(sha))
    assert Artwork.Store.embeddable(sha, 600) == nil
    File.write!(Artwork.Store.path(sha), big)
    assert Artwork.Store.embeddable(sha, 600) == small
  end

  test "a Release's own cover.jpg is offered as itself, not folded into a larger lookalike", %{
    dir: dir
  } do
    cowboys = release("Cowboys")
    Artwork.check(cowboys.id)

    # The same picture, bigger, found at a store.
    bigger = File.read!(image!(Path.join(dir, ".art/store.jpg"), "testsrc", 2400))
    sha = Artwork.Store.put(bigger)
    Image.measure(bigger)

    Repo.insert!(%Artwork.Source{
      release_id: cowboys.id,
      source: "deezer",
      external_id: "1",
      images: [%{"sha256" => sha, "front" => true}],
      fetched_at: DateTime.utc_now(:second)
    })

    choices = Fix.choices(cowboys.id)
    own = Enum.filter(choices, & &1.own)

    assert [%{where: ["Cover.jpg"], width: 1200}] = own
    assert Enum.any?(choices, &(is_nil(&1.own) and &1.width == 2400))

    # Picking the store's is a choice; Cover.jpg stays as it was until then.
    {:ok, plan} = Fix.plan(scope_fixture(:editor), cowboys.id, hd(own).sha256)
    assert plan.pick == hd(own).sha256
  end

  test "a lone picture is re-marked as front and written out as it is, and undo puts it all back",
       %{editor: editor, dir: dir} do
    shut = release("Shut Up")
    file = Path.join([dir, "Shut Up", "1.mp3"])
    [before] = pictures(file)

    {:ok, plan} = Fix.plan(editor, shut.id)
    assert [%{"path" => cover, "from" => nil}] = plan.folder
    assert Path.basename(cover) == "cover.png"

    {:ok, change} = Fix.start(editor, shut.id)
    drain()

    assert [%{"type" => 3, "sha256" => sha}] = pictures(file)
    assert sha == before["sha256"]
    assert Image.sha256(File.read!(cover)) == sha
    assert problems("Shut Up") == []

    {:ok, undo} = Revert.plan(editor, {:release, shut.id}, {:undo, change.id})
    assert [%{"path" => ^cover, "to" => nil}] = undo.folder
    {:ok, _} = Revert.create(editor, {:release, shut.id}, undo)
    drain()

    assert [%{"type" => 0}] = pictures(file)
    refute File.exists?(cover)
    assert %{problems: ["embedded_only", "not_front"]} = row("Shut Up")
  end

  test "the folder and the files are chosen apart, and each undoes", %{editor: editor, dir: dir} do
    mixed = release("Mixed")
    cover_jpg = Path.join([dir, "Mixed", "Cover.jpg"])
    folder_before = File.read!(cover_jpg)
    file = Path.join([dir, "Mixed", "1.flac"])
    [embedded_before] = pictures(file)

    choices = Fix.choices(mixed.id)
    in_folder = Enum.find(choices, &(&1.folder == ["Cover.jpg"]))
    in_files = Enum.find(choices, &(&1.embedded == 2))
    assert in_folder && in_files && in_folder != in_files

    # Files only: the folder's picture is embedded; Cover.jpg is untouched.
    {:ok, plan} = Fix.plan_picks(editor, mixed.id, %{embed: in_folder.sha256, folder: nil})
    assert plan.folder == []
    assert length(plan.files) == 2

    {:ok, change} = Fix.apply_picks(editor, mixed.id, %{embed: in_folder.sha256, folder: nil})
    drain()

    assert [%{"type" => 3, "sha256" => sha}] = pictures(file)
    assert sha != embedded_before["sha256"]
    assert File.read!(cover_jpg) == folder_before

    {:ok, undo} = Revert.plan(editor, {:release, mixed.id}, {:undo, change.id})
    {:ok, _} = Revert.create(editor, {:release, mixed.id}, undo)
    drain()
    assert [%{"sha256" => back}] = pictures(file)
    assert back == embedded_before["sha256"]

    # Folder only: the files' picture becomes the folder's; files untouched.
    {:ok, plan} = Fix.plan_picks(editor, mixed.id, %{embed: nil, folder: in_files.sha256})
    assert plan.files == []
    assert [%{"to" => nil}, %{"from" => nil}] = plan.folder

    {:ok, change} = Fix.apply_picks(editor, mixed.id, %{embed: nil, folder: in_files.sha256})
    drain()
    refute File.exists?(cover_jpg)
    assert [%{"sha256" => ^back}] = pictures(file)

    {:ok, undo} = Revert.plan(editor, {:release, mixed.id}, {:undo, change.id})
    {:ok, _} = Revert.create(editor, {:release, mixed.id}, undo)
    drain()
    assert File.read!(cover_jpg) == folder_before
  end

  test "when the art disagrees, the Editor picks; the old cover is kept for undo",
       %{editor: editor, dir: dir} do
    mixed = release("Mixed")
    {:ok, plan} = Fix.plan(editor, mixed.id)
    assert plan.needs_pick
    assert {:error, :needs_pick} = Fix.start(editor, mixed.id)

    embedded = Enum.find(plan.choices, &(&1.where == ["embedded in 2"]))
    {:ok, plan} = Fix.plan(editor, mixed.id, embedded.sha256)
    old = Path.join([dir, "Mixed", "Cover.jpg"])
    new = Path.join([dir, "Mixed", "Cover.png"])
    assert [%{"path" => ^old, "to" => nil}, %{"path" => ^new, "from" => nil}] = plan.folder
    assert plan.files == []

    {:ok, change} = Fix.start(editor, mixed.id, embedded.sha256)
    drain()
    refute File.exists?(old)
    assert problems("Mixed") == []

    {:ok, undo} = Revert.plan(editor, {:release, mixed.id}, {:undo, change.id})
    {:ok, _} = Revert.create(editor, {:release, mixed.id}, undo)
    drain()
    assert File.exists?(old)
    refute File.exists?(new)
  end

  test "a folder image changed after the preview is left alone", %{editor: editor} do
    shut = release("Shut Up")
    {:ok, plan} = Fix.plan(editor, shut.id)
    [%{"path" => cover}] = plan.folder
    {:ok, change} = Fix.start(editor, shut.id)

    # Another tool writes a cover in the meantime.
    image!(cover, "mandelbrot", 500)
    drain()

    change = Repo.reload!(change)

    assert [%{"status" => "failed", "error" => "It changed since the preview" <> _}] =
             change.details["folder"]

    assert %Image{width: 500} = Image.measure(File.read!(cover))
  end

  test "Viewers can't fix", %{} do
    assert {:error, :unauthorized} = Fix.plan(scope_fixture(:viewer), release("Cowboys").id)
  end
end
