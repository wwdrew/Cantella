defmodule Cantella.Artwork.SearchTest do
  # MusicBrainz's contact is app-wide config.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.Library
  alias Cantella.Artwork.{Fix, Search, Sources}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  @ours "11111111-0000-4000-8000-000000000001"
  @theirs "22222222-0000-4000-8000-000000000002"

  setup %{tmp_dir: dir} do
    connect_musicbrainz()

    art = Path.join(dir, ".art")
    ours = File.read!(image!(Path.join(art, "ours.png"), "testsrc", 1200))
    theirs = File.read!(image!(Path.join(art, "theirs.png"), "smptebars", 1400))
    apple = File.read!(image!(Path.join(art, "apple.png"), "mandelbrot", 3000))
    deezer = File.read!(image!(Path.join(art, "deezer.png"), "rgbtestsrc", 1000))

    # MusicBrainz: our edition (same barcode) and another.
    stub_musicbrainz(fn conn ->
      Req.Test.json(conn, %{
        "releases" => [
          %{"id" => @ours, "barcode" => "7041888512321", "date" => "2010", "country" => "NO"},
          %{"id" => @theirs, "barcode" => "999", "date" => "2014", "country" => "US"}
        ]
      })
    end)

    Req.Test.stub(Cantella.Deezer.Client, fn conn ->
      Req.Test.json(conn, %{
        "data" => [
          %{
            "title" => "Blackjazz",
            "artist" => %{"name" => "Shining"},
            "cover_xl" => "https://e-cdns-images.dzcdn.net/1000.jpg"
          },
          # Someone else's: never offered.
          %{
            "title" => "Blackjazz (8-bit)",
            "artist" => %{"name" => "Quinton Sung"},
            "cover_xl" => "https://e-cdns-images.dzcdn.net/8bit.jpg"
          }
        ]
      })
    end)

    Req.Test.stub(Cantella.Artwork.Client, fn conn ->
      case {conn.host, conn.request_path} do
        {"itunes.apple.com", "/search"} ->
          Req.Test.json(conn, %{
            "results" => [
              %{
                "artistName" => "Shining",
                "collectionName" => "Blackjazz (Deluxe)",
                "releaseDate" => "2010-01-29T08:00:00Z",
                "artworkUrl100" => "https://is1.mzstatic.com/image/a/100x100bb.jpg"
              },
              # A tribute whose title contains the album's: never offered.
              %{
                "artistName" => "Vitamin String Quartet",
                "collectionName" => "Strung Out On Blackjazz",
                "artworkUrl100" => "https://is1.mzstatic.com/image/b/100x100bb.jpg"
              }
            ]
          })

        {_, "/image/a/3000x3000bb.jpg"} ->
          Plug.Conn.send_resp(conn, 200, apple)

        {_, "/release/" <> @ours <> "/front"} ->
          Plug.Conn.send_resp(conn, 200, ours)

        {_, "/release/" <> @theirs <> "/front"} ->
          Plug.Conn.send_resp(conn, 200, theirs)

        # The decoys' covers download fine: only matching leaves them out.

        {_, "/8bit.jpg"} ->
          Plug.Conn.send_resp(conn, 200, theirs)

        {_, "/image/b/3000x3000bb.jpg"} ->
          Plug.Conn.send_resp(conn, 200, apple)

        {_, "/1000.jpg"} ->
          Plug.Conn.send_resp(conn, 200, deezer)

        _ ->
          Plug.Conn.send_resp(conn, 404, "")
      end
    end)

    audio_file!(Path.join([dir, "music", "Shining", "Blackjazz", "01.flac"]),
      tags: %{
        artist: "Shining",
        album_artist: "Shining",
        album: "Blackjazz",
        title: "T1",
        track: 1,
        BARCODE: "7041888512321"
      }
    )

    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{name: "Music", path: Path.join(dir, "music")})

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{release: Repo.get_by!(Release, title: "Blackjazz")}
  end

  test "finds covers everywhere, each with how specific it is to the Release", %{release: release} do
    assert {:ok, 4} = Search.run(release.id)

    covers = Sources.covers(release.id, search: true)
    by_tier = covers |> Enum.group_by(& &1["tier"]) |> Map.new(fn {t, cs} -> {t, length(cs)} end)
    assert by_tier == %{"edition" => 1, "album" => 1, "store" => 2}

    # Apple's is asked for at its largest.
    assert Enum.find(covers, &(&1["source"] == "itunes"))["width"] == 3000
    assert Enum.find(covers, &(&1["tier"] == "edition"))["label"] =~ "MusicBrainz · 2010 · NO"

    # Searched covers are never mistaken for the linked edition's.
    assert Sources.covers(release.id) == []
  end

  test "the best cover is this edition's, even when a store's is bigger", %{release: release} do
    {:ok, _} = Search.run(release.id)
    Cantella.Artwork.check(release.id)

    choices = Fix.choices(release.id)
    best = Fix.best(choices)
    assert best.tier == "edition"
    assert best.width == 1200
    assert Enum.any?(choices, &(&1.tier == "store" and &1.width == 3000))

    # Chosen, it plans like any cover: a folder image and every file embedded.
    {:ok, plan} = Fix.plan(scope_fixture(:editor), release.id, best.sha256)
    assert plan.pick == best.sha256
    assert [_] = plan.folder
    assert [_] = plan.files
  end

  test "nothing is chosen for you without asking", %{release: release} do
    {:ok, _} = Search.run(release.id)
    Cantella.Artwork.check(release.id)

    assert {:ok, %{pick: nil, needs_pick: true}} = Fix.plan(scope_fixture(:editor), release.id)
  end
end
