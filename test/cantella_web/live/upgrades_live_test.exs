defmodule CantellaWeb.UpgradesLiveTest do
  use CantellaWeb.ConnCase, async: true
  use Oban.Testing, repo: Cantella.Repo

  import Phoenix.LiveViewTest

  alias Cantella.Repo
  alias Cantella.Acquisition.{Download, Wanted}
  alias Cantella.Catalogue.{Artist, Recording, Release, Track}
  alias Cantella.Library.{AudioFile, RecycleBin, StorageRoot}

  @moduletag :tmp_dir

  setup :log_in_admin

  setup %{tmp_dir: dir} do
    music = Path.join(dir, "music")
    File.mkdir_p!(Path.join(music, "Curve"))
    root = Repo.insert!(%StorageRoot{name: "Music", path: music})
    artist = Repo.insert!(%Artist{name: "Curve", name_key: "curve"})

    release =
      Repo.insert!(%Release{title: "Coming Up Roses", grouping_key: "cur", artist_id: artist.id})

    recording = Repo.insert!(%Recording{title: "Coming Up Roses"})

    track =
      Repo.insert!(%Track{
        release_id: release.id,
        recording_id: recording.id,
        title: "Coming Up Roses",
        track_number: 1,
        position_key: "1-1"
      })

    add = fn name, attrs ->
      File.write!(Path.join([music, "Curve", name]), "audio")

      Repo.insert!(
        struct(
          %AudioFile{
            storage_root_id: root.id,
            relative_path: "Curve/#{name}",
            size: 5,
            mtime: ~U[2026-01-01 00:00:00Z],
            last_seen_at: DateTime.utc_now(),
            track_id: track.id
          },
          attrs
        )
      )
    end

    add.("01.mp3", %{format: :mp3, codec: "mp3", bitrate: 320_000})
    %{release: release, artist: artist, add: add, dir: dir}
  end

  test "want an upgrade from a Release page; it's under Cutoff Unmet", %{
    conn: conn,
    release: release
  } do
    {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}")

    assert has_element?(
             view,
             "#release-upgrade",
             "You have this as MP3 320, and your target quality is FLAC"
           )

    view |> element("#want-upgrade") |> render_click()
    assert has_element?(view, "#release-upgrade", "An upgrade is Wanted")

    {:ok, wanted, _html} = live(conn, ~p"/wanted?tab=cutoff")
    assert has_element?(wanted, ".wanted-held", "Held as")
    assert has_element?(wanted, ".wanted-held", "MP3 320")

    {:ok, missing, _html} = live(conn, ~p"/wanted")
    assert has_element?(missing, "#wanted-empty")
  end

  test "an upgrade's notice: remove the lossy files to the Recycle Bin, then empty it",
       %{conn: conn, release: release, artist: artist, add: add, dir: dir, user: user} do
    add.("01.flac", %{format: :flac, codec: "flac", bit_depth: 16})

    wanted =
      Repo.insert!(%Wanted{
        artist_id: artist.id,
        source: "library",
        item_type: "release",
        item_id: release.id,
        title: release.title,
        fulfilled_at: DateTime.utc_now()
      })

    upgrade =
      Repo.insert!(%Download{
        client_ref: "x",
        title: "Curve - Coming Up Roses [FLAC]",
        protocol: "torrent",
        status: :imported,
        imported_at: DateTime.utc_now(),
        release_id: release.id,
        wanted_id: wanted.id,
        upgrade_from: "mp3_320",
        upgrade_release_id: release.id,
        grabbed_by_id: user.id
      })

    {:ok, overview, _html} = live(conn, ~p"/")
    render_async(overview, 5_000)

    assert has_element?(
             overview,
             "#attention-upgraded-#{upgrade.id}",
             "Upgraded: Coming Up Roses"
           )

    {:ok, view, _html} = live(conn, ~p"/downloads/#{upgrade.id}")
    assert has_element?(view, "#upgraded", "Now held as FLAC, alongside the MP3 320")
    assert has_element?(view, "#upgraded", "Music: Curve/01.mp3")
    # No Recycle Bin yet: removing waits for one.
    assert has_element?(view, "#remove-lossy[disabled]")

    {:ok, bin, _html} = live(conn, ~p"/recycle-bin")
    assert has_element?(bin, "#recycle-bin-stats", "No Recycle Bin is set")

    bin
    |> form("#recycle-bin-settings", %{path: Path.join(dir, "bin"), days: "30"})
    |> render_submit()

    assert RecycleBin.path() == Path.join(dir, "bin")

    {:ok, view, _html} = live(conn, ~p"/downloads/#{upgrade.id}")
    view |> element("#remove-lossy") |> render_click()
    render_async(view)
    refute has_element?(view, "#upgraded")
    assert File.exists?(Path.join([dir, "bin", "Music", "Curve", "01.mp3"]))

    {:ok, bin, _html} = live(conn, ~p"/recycle-bin")
    [batch] = Repo.all(RecycleBin)
    assert has_element?(bin, "#batch-#{batch.id}", "Coming Up Roses's lossy files")

    bin |> element("#batch-#{batch.id} button", "Empty") |> render_click()
    refute has_element?(bin, "#batch-#{batch.id}")
    refute File.exists?(Path.join([dir, "bin", "Music", "Curve", "01.mp3"]))

    # A second Empty (another tab, a double click) or a batch that's gone
    # is told, not a crash.
    assert render_hook(bin, "empty", %{"id" => batch.id}) =~ "already emptied"
    assert render_hook(bin, "dismiss", %{"id" => Ecto.UUID.generate()}) =~ "already gone"
    assert render_hook(bin, "empty", %{"id" => "not-an-id"}) =~ "already gone"
  end
end
