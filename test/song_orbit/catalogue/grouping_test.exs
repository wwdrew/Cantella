defmodule SongOrbit.Catalogue.GroupingTest do
  use SongOrbit.DataCase, async: true

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Catalogue, Library}
  alias SongOrbit.Catalogue.{Grouping, Release, ReleaseGroup}

  @moduletag :tmp_dir

  @blackjazz_rg "6b0e8c5a-4b0e-4a8e-9a43-6c8e2f8f1a01"
  @live_rg "6b0e8c5a-4b0e-4a8e-9a43-6c8e2f8f1a02"
  @hwp_rg "6b0e8c5a-4b0e-4a8e-9a43-6c8e2f8f1a03"

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    shining = %{"artist" => "Shining", "album_artist" => "Shining"}

    for {folder, tags} <- [
          # The CD, and a later web download of it under the same Master.
          {"blackjazz-cd",
           %{
             "album" => "Blackjazz",
             "date" => "2010",
             "MUSICBRAINZ_RELEASEGROUPID" => @blackjazz_rg,
             "DISCOGS_MASTER_RELEASE_ID" => "227594",
             "CATALOG #" => "INDIE045CD",
             "LABEL" => "Indie Recordings"
           }},
          {"blackjazz-web",
           %{"album" => "Blackjazz", "date" => "2024", "DISCOGS_MASTER_RELEASE_ID" => "227594"}},
          # Two Animals: the same title is never enough.
          {"animal-single", %{"album" => "Animal", "date" => "2018"}},
          {"animal-album", %{"album" => "Animal", "date" => "2019"}},
          # The CD rip and a phone copy saying nothing of its edition; a
          # web download of the same year comes later.
          {"grindstone-a-phone", %{"album" => "Grindstone", "date" => "2007"}},
          {"grindstone-cd",
           %{
             "album" => "Grindstone",
             "date" => "2007",
             "CATALOGNUMBER" => "Indie 027 CD",
             "MEDIA" => "CD"
           }},
          # One Master, two MusicBrainz release groups: the tags disagree.
          {"live-blackjazz",
           %{
             "album" => "Live Blackjazz",
             "date" => "2011",
             "DISCOGS_MASTER_RELEASE_ID" => "503",
             "MUSICBRAINZ_RELEASEGROUPID" => @live_rg
           }},
          {"hwp",
           %{
             "album" => "Blackjazz Live at the Heavy Water Plant",
             "date" => "2024",
             "DISCOGS_MASTER_RELEASE_ID" => "503",
             "MUSICBRAINZ_RELEASEGROUPID" => @hwp_rg,
             "BARCODE" => "3617387955389"
           }}
        ] do
      audio_file!(Path.join([dir, folder, "1.flac"]),
        tags: shining |> Map.merge(tags) |> Map.merge(%{"title" => "One", "track" => "1"}),
        seconds: 0.1
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{editor: scope_fixture(:editor), admin: admin, root: root, dir: dir}
  end

  defp release(title, year), do: Repo.get_by!(Release, title: title, year: year)

  defp together?(a, b), do: Repo.reload!(a).release_group_id == Repo.reload!(b).release_group_id

  test "editions group by their tags' IDs, never by title" do
    cd = release("Blackjazz", 2010)
    web = release("Blackjazz", 2024)

    assert together?(cd, web)
    refute together?(release("Animal", 2018), release("Animal", 2019))

    group = Repo.get!(ReleaseGroup, Repo.reload!(cd).release_group_id)
    assert %{title: "Blackjazz", year: 2010} = group
    assert [%Release{year: 2024}] = Grouping.editions(Repo.reload!(cd))

    assert %{catalog_number: "INDIE045CD", label: "Indie Recordings", barcode: nil} = cd

    assert Repo.aggregate(ReleaseGroup, :count) == 6
  end

  test "differing Edition details make editions; a missing one never splits", %{
    admin: admin,
    root: root,
    dir: dir
  } do
    audio_file!(Path.join([dir, "grindstone-web", "1.flac"]),
      tags: %{
        "artist" => "Shining",
        "album_artist" => "Shining",
        "album" => "Grindstone",
        "date" => "2007",
        "MEDIA" => "Digital Media",
        "title" => "One",
        "track" => "1"
      },
      seconds: 0.1
    )

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    assert [cd, web] =
             Repo.all(from r in Release, where: r.title == "Grindstone", order_by: r.media)

    assert %{media: "CD", catalog_number: "Indie 027 CD"} = cd
    assert %{media: "Digital Media", catalog_number: nil} = web

    # The phone copy is a Copy of the CD, not an edition of its own.
    assert Repo.aggregate(
             from(t in SongOrbit.Catalogue.Track,
               join: f in assoc(t, :audio_files),
               where: t.release_id == ^cd.id
             ),
             :count
           ) == 2

    assert together?(cd, web)
  end

  test "editing an edition's catalogue number keeps its Release", %{editor: editor} do
    cd = Repo.get_by!(Release, title: "Grindstone", media: "CD")
    {:ok, release} = Catalogue.get_release(editor, cd.id)

    {:ok, plan} =
      SongOrbit.Tagging.plan(editor, release, %{
        release: %{catalog_number: "INDIE 099"},
        tracks: %{}
      })

    {:ok, _change} = SongOrbit.Tagging.create_change(editor, release, plan)
    Oban.drain_queue(queue: :tags)

    assert %{catalog_number: "INDIE 099", media: "CD"} = Repo.reload!(cd)
    assert Repo.aggregate(from(r in Release, where: r.title == "Grindstone"), :count) == 1
  end

  test "one Master with two release groups waits for an Editor", %{editor: editor} do
    live = release("Live Blackjazz", 2011)
    hwp = release("Blackjazz Live at the Heavy Water Plant", 2024)
    refute together?(live, hwp)

    assert [%{reason: :tags_disagree, choice: nil}] = Grouping.disagreements()
    assert [_] = Grouping.disagreements(hwp.id)
    assert [] = Grouping.disagreements(release("Animal", 2018).id)

    :ok = Grouping.settle(editor, live.id, hwp.id, :same)
    assert together?(live, hwp)
    assert Grouping.disagreements() == []
  end

  test "Not the same album keeps an edition apart, until the tags are followed", %{
    editor: editor
  } do
    cd = release("Blackjazz", 2010)
    web = release("Blackjazz", 2024)

    :ok = Grouping.not_same_album(editor, web.id)
    refute together?(cd, web)
    assert [%{reason: :tags_say_same}] = Grouping.disagreements(web.id)

    # Cataloguing again doesn't undo it.
    Catalogue.recatalogue_release!(web.id)
    refute together?(cd, web)

    :ok = Grouping.settle(editor, cd.id, web.id, :follow)
    assert together?(cd, web)
    assert Grouping.disagreements(web.id) == []
  end

  test "Same album as… groups two Releases, and keeping it settles it", %{editor: editor} do
    single = release("Animal", 2018)
    album = release("Animal", 2019)
    album_group = Repo.reload!(album).release_group_id

    :ok = Grouping.same_album(editor, single.id, album.id)
    assert together?(single, album)
    assert Grouping.disagreements() |> Enum.all?(&(&1.reason == :tags_disagree))

    # Against the tags: the choice stands, and waits until it's kept.
    live = release("Live Blackjazz", 2011)
    :ok = Grouping.same_album(editor, live.id, release("Blackjazz", 2010).id)
    assert together?(live, release("Blackjazz", 2010))
    assert Enum.any?(Grouping.disagreements(live.id), &(&1.reason == :tags_say_apart))

    :ok = Grouping.settle(editor, live.id, release("Blackjazz", 2010).id, :keep)
    refute Enum.any?(Grouping.disagreements(live.id), &(&1.reason == :tags_say_apart))

    # A group keeps its id while most of its Releases stay.
    assert Repo.reload!(album).release_group_id in [
             album_group,
             Repo.reload!(single).release_group_id
           ]

    assert {:error, :unauthorized} =
             Grouping.same_album(scope_fixture(:viewer), single.id, album.id)
  end
end
