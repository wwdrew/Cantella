defmodule SongOrbit.ArtworkSourcesTest do
  # Tokens and contacts are app-wide config, so these run apart from async tests.
  use SongOrbit.DataCase, async: false

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures
  import SongOrbit.DiscogsFixtures
  import SongOrbit.MusicBrainzFixtures

  alias SongOrbit.{Artwork, Library}
  alias SongOrbit.Artwork.{Fix, Image, Pictures}
  alias SongOrbit.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_musicbrainz()
    stub_musicbrainz()
    connect_discogs()
    stub_discogs()

    art = Path.join(dir, ".art")

    covers = %{
      "/release/#{hwp()}/1.jpg" => image!(Path.join(art, "hwp.png"), "smptebars", 1400),
      "/release/#{blackjazz_cd()}/2.jpg" => image!(Path.join(art, "cd.png"), "testsrc", 1200),
      "/blackjazz-front.jpeg" => image!(Path.join(art, "discogs.png"), "mandelbrot", 600)
    }

    linked = [hwp(), blackjazz_cd()]

    Req.Test.stub(SongOrbit.Artwork.Client, fn conn ->
      case {conn.host, conn.request_path} do
        {"coverartarchive.org", "/release/" <> mbid}
        when mbid == hd(linked) or mbid == hd(tl(linked)) ->
          image = if mbid == hwp(), do: "1", else: "2"

          Req.Test.json(conn, %{
            "images" => [
              %{
                "front" => false,
                "types" => ["Back"],
                "image" => "https://coverartarchive.org/release/#{mbid}/9.jpg"
              },
              %{
                "front" => true,
                "types" => ["Front"],
                "image" => "https://coverartarchive.org/release/#{mbid}/#{image}.jpg"
              }
            ]
          })

        {_host, path} when is_map_key(covers, path) ->
          Plug.Conn.send_resp(conn, 200, File.read!(covers[path]))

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
      # No art; linked to an edition with a front cover.
      {"HWP", %{"MUSICBRAINZ_ALBUMID" => hwp()}, nil},
      # A small copy of its edition's cover.
      {"Blackjazz CD", %{"MUSICBRAINZ_ALBUMID" => blackjazz_cd()}, {"testsrc", 500}},
      # Linked on Discogs only; its own cover is another picture.
      {"Blackjazz", %{"DISCOGS" => "2131338"}, {"smptebars", 1200}},
      # No art and no link.
      {"Spawn", %{}, nil}
    ]

    for {album, tags, cover} <- albums, n <- [1, 2] do
      folder = Path.join(dir, album)

      audio_file!(Path.join(folder, "#{n}.flac"),
        tags:
          Map.merge(tags, %{
            "album" => album,
            "album_artist" => "Shining",
            "title" => "T#{n}",
            "track" => "#{n}"
          }),
        seconds: n / 10
      )

      with {pattern, size} <- cover, do: image!(Path.join(folder, "Cover.jpg"), pattern, size)
    end

    {:ok, _} = Library.start_scan(admin, root)
    drain()
    %{editor: scope_fixture(:editor), dir: dir}
  end

  defp drain do
    for queue <- [
          :scans,
          :inspect,
          :catalogue,
          :musicbrainz,
          :discogs,
          :artwork,
          :tags,
          :catalogue,
          :artwork
        ],
        do: Oban.drain_queue(queue: queue, with_safety: false, with_recursion: true)
  end

  defp release(title), do: Repo.get_by!(Release, title: title)
  defp row(title), do: Enum.find(Artwork.list(), &(&1.release.title == title))

  test "a Release with no art is filled from its edition's front cover", %{
    editor: editor,
    dir: dir
  } do
    assert %{
             problems: ["no_artwork"],
             check: %{edition: %{"source" => "musicbrainz", "width" => 1400}}
           } =
             row("HWP")

    {:ok, plan} = Fix.plan(editor, release("HWP").id)
    assert [%{"path" => cover, "from" => nil}] = plan.folder
    assert Path.basename(cover) == "cover.png"
    assert [%{fields: %{front_cover: {nil, "Front cover 1000×1000"}}}, _] = plan.files

    {:ok, _} = Fix.apply(editor, release("HWP").id)
    drain()

    # The folder image is the edition's, exactly as it came.
    assert File.read!(cover) == File.read!(Path.join([dir, ".art", "hwp.png"]))
    {:ok, [%{"type" => 3}]} = Pictures.of(Path.join([dir, "HWP", "1.flac"]))
    refute row("HWP")
  end

  test "a small cover is upgraded to its edition's larger copy, when picked", %{
    editor: editor,
    dir: dir
  } do
    assert %{warnings: ["small"], problems: ["folder_only"]} = row("Blackjazz CD")

    # Without a pick, the fix uses the Release's own copy.
    {:ok, plan} = Fix.plan(editor, release("Blackjazz CD").id)
    assert plan.folder == []
    assert [%{fields: %{front_cover: {nil, "Front cover 500×500"}}}, _] = plan.files

    # Picking the picture takes its largest copy: the edition's.
    [choice] = plan.choices
    assert choice.width == 1200 and "MusicBrainz edition" in choice.where
    {:ok, plan} = Fix.plan(editor, release("Blackjazz CD").id, choice.sha256)
    old = Path.join([dir, "Blackjazz CD", "Cover.jpg"])
    assert [%{"path" => ^old, "to" => nil}, %{"path" => new, "from" => nil}] = plan.folder
    assert Path.basename(new) == "Cover.png"
    assert [%{fields: %{front_cover: {nil, "Front cover 1000×1000"}}}, _] = plan.files

    {:ok, _} = Fix.apply(editor, release("Blackjazz CD").id, choice.sha256)
    drain()
    assert %Image{width: 1200} = Image.measure(File.read!(new))
    refute row("Blackjazz CD")
  end

  test "art showing another picture than the edition's is a warning", %{editor: editor} do
    assert %{problems: ["folder_only"], warnings: ["different_from_edition"], check: check} =
             row("Blackjazz")

    # Discogs' primary image, not the first one.
    assert %{"source" => "discogs", "url" => "https://i.discogs.com/blackjazz-front.jpeg"} =
             check.edition

    assert ["Blackjazz"] = Enum.map(Artwork.list("different_from_edition"), & &1.release.title)

    {:ok, plan} = Fix.plan(editor, release("Blackjazz").id)
    assert Enum.map(plan.choices, & &1.where) == [["Cover.jpg"], ["Discogs edition"]]
  end

  test "a Release with no art and no link waits for an edition" do
    assert %{problems: ["no_artwork"], check: %{edition: nil, edition_linked: false}} =
             row("Spawn")
  end

  test "an edition without a front cover leaves the Release as it is" do
    Req.Test.stub(SongOrbit.Artwork.Client, fn conn ->
      Plug.Conn.send_resp(conn, 404, "Not Found")
    end)

    hwp = release("HWP")
    Repo.delete_all(SongOrbit.Artwork.Source)
    :ok = Artwork.perform(%{"task" => "sources", "release_id" => hwp.id})
    drain()

    assert %{problems: ["no_artwork"], check: %{edition: nil, edition_linked: true}} = row("HWP")
  end
end
