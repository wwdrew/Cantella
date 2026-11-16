defmodule SongOrbit.ArtworkFallbackTest do
  # Contacts are app-wide config, so these run apart from async tests.
  use SongOrbit.DataCase, async: false

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures
  import SongOrbit.MusicBrainzFixtures
  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias SongOrbit.{Artwork, Library}
  alias SongOrbit.Artwork.Fix
  alias SongOrbit.Catalogue.Release
  alias SongOrbit.Tagging.Revert

  @moduletag :tmp_dir

  @group "aaaaaaaa-0000-4000-8000-000000000001"

  setup %{tmp_dir: dir} do
    connect_musicbrainz()
    stub_musicbrainz()

    art = Path.join(dir, ".art")
    album_front = image!(Path.join(art, "album.png"), "testsrc", 1200)
    front = image!(Path.join(art, "front.png"), "smptebars", 1200)
    back = image!(Path.join(art, "back.jpg"), "mandelbrot", 600)
    group = @group
    edition = hwp()

    Req.Test.stub(SongOrbit.Artwork.Client, fn conn ->
      base = "https://coverartarchive.org"

      case conn.request_path do
        "/release-group/" <> ^group ->
          Req.Test.json(conn, %{
            "images" => [%{"front" => true, "types" => ["Front"], "image" => "#{base}/g/1.png"}]
          })

        "/release/" <> ^edition ->
          Req.Test.json(conn, %{
            "images" => [
              %{"front" => true, "types" => ["Front"], "image" => "#{base}/e/1.png"},
              %{"front" => false, "types" => ["Back", "Spine"], "image" => "#{base}/e/2.jpg"},
              %{"front" => false, "types" => ["Booklet"], "image" => "#{base}/e/3.jpg"},
              %{"front" => false, "types" => ["Booklet"], "image" => "#{base}/e/4.jpg"},
              %{"front" => false, "types" => ["Medium"], "image" => "#{base}/e/5.jpg"}
            ]
          })

        "/g/1.png" ->
          Plug.Conn.send_resp(conn, 200, File.read!(album_front))

        "/e/1.png" ->
          Plug.Conn.send_resp(conn, 200, File.read!(front))

        "/e/" <> _ ->
          Plug.Conn.send_resp(conn, 200, File.read!(back))

        _ ->
          Plug.Conn.send_resp(conn, 404, "Not Found")
      end
    end)

    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    albums = [
      # No edition link, but the tags name its album.
      {"Live Blackjazz", %{"MUSICBRAINZ_RELEASEGROUPID" => @group}},
      # Linked, with its front cover already in the folder.
      {"HWP", %{"MUSICBRAINZ_ALBUMID" => hwp()}}
    ]

    for {album, tags} <- albums, n <- [1, 2] do
      audio_file!(Path.join([dir, album, "#{n}.flac"]),
        tags:
          Map.merge(tags, %{
            "album" => album,
            "album_artist" => "Shining",
            "title" => "T#{n}",
            "track" => "#{n}"
          }),
        seconds: n / 10
      )
    end

    image!(Path.join([dir, "HWP", "cover.png"]), "smptebars", 1200)

    {:ok, _} = Library.start_scan(admin, root)
    drain()
    %{admin: admin, editor: scope_fixture(:editor), dir: dir}
  end

  defp drain do
    for queue <- [
          :scans,
          :inspect,
          :catalogue,
          :musicbrainz,
          :artwork,
          :tags,
          :catalogue,
          :artwork
        ],
        do: Oban.drain_queue(queue: queue, with_safety: false, with_recursion: true)
  end

  defp release(title), do: Repo.get_by!(Release, title: title)

  defp status(title) do
    render_component(&SongOrbitWeb.ArtworkComponents.artwork_status/1,
      id: "status",
      row: Artwork.for_release(release(title).id),
      can_edit: true
    )
  end

  defp row(title), do: Enum.find(Artwork.list(), &(&1.release.title == title))

  test "with no edition link, the album's cover is offered but never chosen for you", %{
    editor: editor
  } do
    assert %{
             problems: ["no_artwork"],
             check: %{edition: nil, album_cover: %{"source" => "musicbrainz_group"}}
           } =
             row("Live Blackjazz")

    {:ok, plan} = Fix.plan(editor, release("Live Blackjazz").id)
    assert plan.needs_pick
    assert [%{album: true, where: ["From the album, not your edition"]} = choice] = plan.choices
    assert {:error, :needs_pick} = Fix.apply(editor, release("Live Blackjazz").id)

    html = status("Live Blackjazz")
    assert html =~ "data-album-cover"
    assert html =~ "Consider the album&#39;s cover…"

    {:ok, plan} = Fix.plan(editor, release("Live Blackjazz").id, choice.sha256)
    assert [%{"to" => _}] = plan.folder
    assert length(plan.files) == 2
  end

  test "the edition's other images, by type, are offered when asked for, named as Picard names them",
       %{admin: admin, editor: editor, dir: dir} do
    assert %{check: %{extras: []}} = Artwork.for_release(release("HWP").id)

    :ok = Artwork.set_image_types(admin, ["Back", "Booklet"])
    assert {:error, :unauthorized} = Artwork.set_image_types(editor, ["Back"])
    drain()

    assert %{check: %{extras: extras}} = Artwork.for_release(release("HWP").id)
    assert Enum.map(extras, & &1["name"]) == ["back.jpg", "booklet.jpg", "booklet (1).jpg"]
    assert status("HWP") =~ "3 more images on the Cover Art Archive: back, booklet, booklet (1)"

    {:ok, plan} = Fix.plan_extras(editor, release("HWP").id)
    assert Enum.all?(plan.folder, &(&1["to"] == nil and &1["download"]))

    {:ok, change} = Fix.apply_extras(editor, release("HWP").id)
    drain()

    for name <- ["back.jpg", "booklet.jpg", "booklet (1).jpg"],
        do: assert(File.exists?(Path.join([dir, "HWP", name])))

    assert %{check: %{extras: []}} = Artwork.for_release(release("HWP").id)

    {:ok, undo} = Revert.plan(editor, {:release, release("HWP").id}, {:undo, change.id})
    {:ok, _} = Revert.create(editor, {:release, release("HWP").id}, undo)
    drain()
    refute File.exists?(Path.join([dir, "HWP", "back.jpg"]))
  end
end
