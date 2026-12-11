defmodule Cantella.SplittingFlowTest do
  # The Recycle Bin and Oban's queues are app-wide.
  use Cantella.DataCase, async: false

  import Ecto.Query

  alias Cantella.{Issues, Library, Repo, Splitting}
  alias Cantella.Catalogue.Release
  alias Cantella.Library.{AudioFile, RecycleBin}

  @moduletag :tmp_dir

  @cue """
  PERFORMER "Overkill"
  TITLE "Horrorscope"
  FILE "Overkill - Horrorscope.flac" WAVE
    TRACK 01 AUDIO
      TITLE "Coma"
      INDEX 01 00:00:00
    TRACK 02 AUDIO
      TITLE "Infectious"
      INDEX 01 00:02:00
    TRACK 03 AUDIO
      TITLE "Blood Money"
      INDEX 01 00:05:00
  """

  defp ffmpeg, do: System.find_executable("ffmpeg") || "ffmpeg"

  setup %{tmp_dir: dir} do
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)
    music = Path.join(dir, "music")
    folder = Path.join([music, "Overkill", "Horrorscope"])
    File.mkdir_p!(folder)

    inputs =
      for {freq, seconds} <- [{440, 2}, {660, 3}, {880, 1.5}],
          arg <- ["-f", "lavfi", "-i", "sine=f=#{freq}:d=#{seconds}:r=44100"],
          do: arg

    {_, 0} =
      System.cmd(
        ffmpeg(),
        ~w(-v error -y) ++
          inputs ++
          [
            "-filter_complex",
            "[0:a][1:a][2:a]concat=n=3:v=0:a=1,aformat=sample_fmts=s16:channel_layouts=stereo[a]",
            "-map",
            "[a]",
            "-metadata",
            "artist=Overkill",
            "-metadata",
            "album_artist=Overkill",
            "-metadata",
            "album=Horrorscope",
            "-metadata",
            "title=Horrorscope",
            Path.join(folder, "Overkill - Horrorscope.flac")
          ]
      )

    File.write!(Path.join(folder, "Overkill - Horrorscope.cue"), @cue)
    File.write!(Path.join(folder, "Overkill - Horrorscope.log"), "a log")

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: music})
    scan(admin, root)

    %{admin: admin, root: root, folder: folder, bin: Path.join(dir, "bin")}
  end

  defp scan(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  defp release(admin) do
    {:ok, release} = Cantella.Catalogue.get_release(admin, Repo.one!(Release).id)
    release
  end

  test "a disc in one file with a cue sheet is flagged, with its tracks read from the cue", %{
    admin: admin
  } do
    release = release(admin)
    assert {:ok, %{cue: cue}} = Splitting.for_release(release)
    assert length(cue.tracks) == 3

    {:ok, [entry]} = Issues.by_release(admin, [release.id])
    assert Enum.any?(entry.problems, &(&1.kind == :disc_image and &1.count == 1))

    {:ok, found} = Splitting.for_release(release)
    assert {:ok, preview} = Splitting.preview(found)
    assert Enum.map(preview.plan, & &1.title) == ["Coma", "Infectious", "Blood Money"]
    refute preview.bin?
  end

  test "with none set, the Recycle Bin is one inside Cantella's data folder", %{
    admin: admin,
    bin: bin
  } do
    Application.put_env(:cantella, :recycle_bin_default, true)
    on_exit(fn -> Application.put_env(:cantella, :recycle_bin_default, false) end)

    assert RecycleBin.path() ==
             Path.join(Application.fetch_env!(:cantella, :data_dir), "recycle-bin")

    assert RecycleBin.default?()
    {:ok, found} = Splitting.for_release(release(admin))
    assert {:ok, %{bin?: true}} = Splitting.preview(found)

    :ok = RecycleBin.set_path(admin, bin)

    refute RecycleBin.default?()
  end

  test "it won't start without a Recycle Bin, and writes nothing", %{
    admin: admin,
    folder: folder
  } do
    assert {:error, "Set a Recycle Bin" <> _} = Splitting.start(admin, release(admin))

    assert Enum.sort(File.ls!(folder)) == [
             "Overkill - Horrorscope.cue",
             "Overkill - Horrorscope.flac",
             "Overkill - Horrorscope.log"
           ]
  end

  test "splitting writes the tracks, proves them, recycles the image and clears the flag", %{
    admin: admin,
    folder: folder,
    bin: bin
  } do
    :ok = RecycleBin.set_path(admin, bin)
    release = release(admin)

    assert :ok = Splitting.start(admin, release)
    # A second tap queues nothing more.
    assert :ok = Splitting.start(admin, release)
    assert [_] = all_enqueued(worker: Cantella.Splitting.Worker)

    Oban.drain_queue(queue: :tags)

    assert Enum.sort(File.ls!(folder)) == [
             "01 - Coma.flac",
             "02 - Infectious.flac",
             "03 - Blood Money.flac",
             "Overkill - Horrorscope.cue",
             "Overkill - Horrorscope.log"
           ]

    assert Repo.get_by!(AudioFile,
             relative_path: "Overkill/Horrorscope/Overkill - Horrorscope.flac"
           ).recycled_at

    assert [_] = Path.wildcard(Path.join(bin, "**/Overkill - Horrorscope.flac"))

    # Tidied before the new tracks are in, the Release isn't lost with
    # the image: its links and edition stay with it.
    Cantella.Catalogue.remove_orphans!()
    assert Repo.get(Release, release.id)

    # It queued its own rescan, so the new tracks join the library.
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    # The image's own track goes with it; the album lists just the tracks.
    assert [%Release{id: same}] = Repo.all(Release)
    assert same == release.id
    titles = release(admin).tracks |> Enum.map(& &1.title)
    assert titles == ["Coma", "Infectious", "Blood Money"]

    refute Repo.get_by!(AudioFile,
             relative_path: "Overkill/Horrorscope/Overkill - Horrorscope.flac"
           ).track_id

    {:ok, entries} = Issues.by_release(admin, Repo.all(from r in Release, select: r.id))
    refute Enum.any?(entries, fn e -> Enum.any?(e.problems, &(&1.kind == :disc_image)) end)
  end

  defp all_enqueued(opts), do: Oban.Testing.all_enqueued(Keyword.put(opts, :repo, Repo))
end
