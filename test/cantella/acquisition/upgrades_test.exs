defmodule Cantella.Acquisition.UpgradesTest do
  use Cantella.DataCase, async: true
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AcquisitionFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Acquisition.{Download, Upgrades, Wanted, Wanting}
  alias Cantella.Catalogue.{Artist, Recording, Release, Track}
  alias Cantella.Library.{AudioFile, RecycleBin, StorageRoot}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    editor = Cantella.AccountsFixtures.scope_fixture(:editor)
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)
    music = Path.join(dir, "music")
    File.mkdir_p!(music)
    root = Repo.insert!(%StorageRoot{name: "Music", path: music})
    artist = Repo.insert!(%Artist{name: "Curve", name_key: "curve"})

    release =
      Repo.insert!(%Release{
        title: "Coming Up Roses",
        grouping_key: "coming up roses",
        artist_id: artist.id,
        release_group_mbid: "8f8f4b1c-3c2b-4a7e-9d0a-111111111111"
      })

    recording = Repo.insert!(%Recording{title: "Coming Up Roses"})

    track =
      Repo.insert!(%Track{
        release_id: release.id,
        recording_id: recording.id,
        title: "Coming Up Roses",
        track_number: 1,
        position_key: "1-1"
      })

    file = fn path, attrs ->
      File.mkdir_p!(Path.dirname(Path.join(music, path)))
      File.write!(Path.join(music, path), "audio of #{path}")

      Repo.insert!(
        struct(
          %AudioFile{
            storage_root_id: root.id,
            relative_path: path,
            size: 100,
            mtime: ~U[2026-01-01 00:00:00Z],
            last_seen_at: DateTime.utc_now(),
            track_id: track.id
          },
          attrs
        )
      )
    end

    mp3 = file.("Curve/Coming Up Roses/01.mp3", %{format: :mp3, codec: "mp3", bitrate: 320_000})

    %{
      editor: editor,
      admin: admin,
      dir: dir,
      root: root,
      artist: artist,
      release: release,
      mp3: mp3,
      add_file: file
    }
  end

  test "what's held, and its cutoff", %{release: release, add_file: file} do
    assert Upgrades.held(release.id) == "mp3_320"
    refute Upgrades.cutoff_met?(release)

    file.("Curve/Coming Up Roses/01.flac", %{format: :flac, codec: "flac", bit_depth: 16})
    assert Upgrades.held(release.id) == "flac"
    assert Upgrades.cutoff_met?(release)

    assert Upgrades.better?("flac", "mp3_320")
    refute Upgrades.better?("mp3_v0", "mp3_320")
  end

  test "wanting an upgrade of an album held below its cutoff", %{editor: editor, release: release} do
    {:ok, wanted} = Upgrades.want(editor, release)

    assert {wanted.source, wanted.item_type, wanted.release_id, wanted.held_quality} ==
             {"musicbrainz", "release-group", release.id, "mp3_320"}

    assert {:ok, [_]} = Upgrades.cutoff_unmet(editor)
    assert {:ok, []} = Wanting.missing(editor)
    assert Upgrades.wanted(release.id).id == wanted.id
  end

  test "an upgrade search only takes something better than what's held", %{
    editor: editor,
    artist: artist
  } do
    stub_acquisition()
    connect_prowlarr(Cantella.AccountsFixtures.scope_fixture(:admin))
    qbittorrent_fixture()
    artist |> Ecto.Changeset.change(name: "Shining") |> Repo.update!()

    held_at = fn quality ->
      Repo.insert!(%Wanted{
        artist_id: artist.id,
        source: "discogs",
        item_type: "master",
        item_id: "227594-#{quality}",
        title: "Blackjazz",
        added_by_id: editor.user.id,
        release_id: nil,
        held_quality: quality
      })
    end

    # Held as 24-bit FLAC already: nothing found is better.
    best = held_at.("flac_24")
    :ok = Wanting.search(best)
    assert Repo.aggregate(Download, :count) == 0
    assert Repo.reload!(best).last_result == "Found 4, but none fits the Download Rules"

    # Held as MP3: the 24-bit FLAC is better.
    mp3 = held_at.("mp3_320")
    :ok = Wanting.search(mp3)
    assert [%Download{title: "Shining - Blackjazz 24bit FLAC"}] = Repo.all(Download)
  end

  describe "after an import" do
    setup %{editor: editor, release: release, artist: artist} do
      wanted =
        Repo.insert!(%Wanted{
          artist_id: artist.id,
          source: "musicbrainz",
          item_type: "release-group",
          item_id: release.release_group_mbid,
          title: release.title,
          added_by_id: editor.user.id
        })

      %{wanted: wanted}
    end

    defp imported(wanted, release) do
      Repo.insert!(%Download{
        client_ref: Ecto.UUID.generate(),
        title: "Curve - Coming Up Roses",
        protocol: "torrent",
        status: :imported,
        wanted_id: wanted.id,
        release_id: release.id,
        imported_at: DateTime.utc_now()
      })
    end

    test "below the cutoff it stays Wanted, held; an upgrade then fulfils it and says so",
         %{wanted: wanted, release: release, add_file: file, editor: editor, dir: dir} do
      :ok = Upgrades.after_import(imported(wanted, release))

      wanted = Repo.reload!(wanted)

      assert {wanted.fulfilled_at, wanted.release_id, wanted.held_quality} ==
               {nil, release.id, "mp3_320"}

      assert_enqueued(
        worker: Cantella.Acquisition.Worker,
        args: %{"task" => "search_wanted", "wanted_id" => wanted.id}
      )

      # The FLAC arrives, alongside.
      file.("Curve/Coming Up Roses/01.flac", %{format: :flac, codec: "flac", bit_depth: 16})
      upgrade = imported(wanted, release)
      :ok = Upgrades.after_import(upgrade)

      assert Repo.reload!(wanted).fulfilled_at
      upgrade = Repo.reload!(upgrade)
      assert {upgrade.upgrade_from, upgrade.upgrade_release_id} == {"mp3_320", release.id}
      assert [%{id: id}] = Upgrades.notices()
      assert id == upgrade.id

      # Its lossy files can't go anywhere until there's a Recycle Bin.
      upgrade = Repo.preload(upgrade, :release)
      assert [%AudioFile{format: :mp3}] = Upgrades.lossy_left(upgrade)
      assert {:error, "Set a Recycle Bin" <> _} = Upgrades.remove_lossy(editor, upgrade)

      :ok =
        RecycleBin.set_path(
          Cantella.AccountsFixtures.scope_fixture(:admin),
          Path.join(dir, "bin")
        )

      {:ok, batch} = Upgrades.remove_lossy(editor, upgrade)

      assert [%{"to" => to}] = batch.entries
      assert to == Path.join([dir, "bin", "Music", "Curve/Coming Up Roses/01.mp3"])
      assert File.read!(to) == "audio of Curve/Coming Up Roses/01.mp3"
      refute File.exists?(Path.join([dir, "music", "Curve/Coming Up Roses/01.mp3"]))
      assert Upgrades.notices() == []
    end

    test "Keep both dismisses the notice and changes nothing", %{
      wanted: wanted,
      release: release,
      add_file: file,
      editor: editor
    } do
      wanted
      |> Ecto.Changeset.change(release_id: release.id, held_quality: "mp3_320")
      |> Repo.update!()

      file.("Curve/Coming Up Roses/01.flac", %{format: :flac, codec: "flac", bit_depth: 16})
      upgrade = imported(wanted, release)
      :ok = Upgrades.after_import(upgrade)

      {:ok, _} = Upgrades.keep_both(editor, Repo.reload!(upgrade))
      assert Upgrades.notices() == []
      assert Upgrades.held(release.id) == "flac"
      assert length(Upgrades.lossy_left(Repo.reload!(upgrade))) == 1
    end
  end

  describe "the Recycle Bin" do
    test "is never inside a Storage Root", %{admin: admin, dir: dir} do
      assert {:error, "Give an absolute path" <> _} = RecycleBin.set_path(admin, "bin")
      assert {:error, message} = RecycleBin.set_path(admin, Path.join([dir, "music", "bin"]))
      assert message =~ "overlaps the Storage Root Music"
      assert {:error, _} = RecycleBin.set_path(admin, dir)
      assert :ok = RecycleBin.set_path(admin, Path.join(dir, "bin"))
    end

    test "recycled files are gone, not missing, until emptied", %{
      admin: admin,
      editor: editor,
      dir: dir,
      mp3: mp3
    } do
      :ok = RecycleBin.set_path(admin, Path.join(dir, "bin"))

      {:ok, batch} =
        RecycleBin.recycle(editor, [Repo.preload(mp3, :storage_root)],
          title: "Coming Up Roses's lossy files"
        )

      mp3 = Repo.reload!(mp3)
      assert mp3.recycled_at && mp3.missing_since
      {:ok, overview} = Library.overview(editor)
      assert overview.missing == 0

      assert %{count: 1, size: 100} = RecycleBin.stats()
      assert RecycleBin.waiting() == []

      # After the days set, it's listed; Dismiss stops that.
      batch
      |> Ecto.Changeset.change(inserted_at: DateTime.add(DateTime.utc_now(), -31 * 86_400))
      |> Repo.update!()

      assert [_] = RecycleBin.waiting()
      {:ok, _} = RecycleBin.dismiss(editor, Repo.reload!(batch))
      assert RecycleBin.waiting() == []

      [%{"to" => to}] = batch.entries
      {:ok, _} = RecycleBin.empty(editor, Repo.reload!(batch))
      refute File.exists?(to)
      assert RecycleBin.stats().count == 0
    end
  end

  describe "completing an album with tracks missing" do
    test "wants a complete copy at any quality, and says so", %{editor: editor, release: release} do
      {:ok, wanted} = Upgrades.complete(editor, release)

      assert wanted.release_id == release.id
      assert wanted.held_quality == nil
      assert Upgrades.completing?(wanted)
      assert Upgrades.wanted(release.id).id == wanted.id
      assert_enqueued(worker: Cantella.Acquisition.Worker)

      {:ok, upgrade} = Upgrades.want(editor, release)
      refute Upgrades.completing?(upgrade)
    end

    test "the plan leaves out what's already Wanted; confirming it can be undone", %{
      editor: editor,
      release: release,
      artist: artist
    } do
      other =
        Repo.insert!(%Release{title: "Cherry Peel", grouping_key: "cp", artist_id: artist.id})

      {:ok, _} = Upgrades.complete(editor, release)
      assert {:ok, [only]} = Upgrades.completion_plan(editor, [release.id, other.id])
      assert only.id == other.id

      {:ok, ids} = Upgrades.complete_many(editor, [only])
      assert [_] = ids
      assert {:ok, 0} = Upgrades.undo_complete(editor, ids)
      assert Upgrades.wanted(other.id) == nil
    end

    test "an entry with a download already isn't undone", %{editor: editor, release: release} do
      {:ok, wanted} = Upgrades.complete(editor, release)

      Repo.insert!(%Download{
        wanted_id: wanted.id,
        artist_id: release.artist_id,
        title: "x",
        client_ref: "abc",
        protocol: "torrent",
        status: :downloading
      })

      assert {:ok, 1} = Upgrades.undo_complete(editor, [wanted.id])
      assert Upgrades.wanted(release.id)
    end

    test "only an Editor", %{release: release} do
      viewer = Cantella.AccountsFixtures.scope_fixture(:viewer)
      assert {:error, :unauthorized} = Upgrades.complete(viewer, release)
      assert {:error, :unauthorized} = Upgrades.completion_plan(viewer, [release.id])
      assert {:error, :unauthorized} = Upgrades.complete_many(viewer, [release])
      assert {:error, :unauthorized} = Upgrades.undo_complete(viewer, [])
    end
  end
end
