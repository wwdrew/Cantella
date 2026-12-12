defmodule Cantella.RipLogsTest do
  # Scans real FLACs made with ffmpeg.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures

  alias Cantella.{Library, Repo, RipLogs}
  alias Cantella.Catalogue.Release
  alias Cantella.Library.AudioFile

  @moduletag :tmp_dir

  @folder "Shining - Blackjazz [IOGMAR 016]"

  # A CD-quality FLAC exactly `sectors` long (588 stereo samples each).
  defp cd_flac!(path, sectors, tags) do
    File.mkdir_p!(Path.dirname(path))
    raw = path <> ".raw"
    File.write!(raw, :crypto.strong_rand_bytes(sectors * 588 * 4))
    metadata = Enum.flat_map(tags, fn {k, v} -> ["-metadata", "#{k}=#{v}"] end)

    args =
      ~w(-nostdin -v error -y -f s16le -ar 44100 -ac 2 -i) ++ [raw] ++ metadata ++ [path]

    {_, 0} = System.cmd("ffmpeg", args, stderr_to_stdout: true)
    File.rm!(raw)
    path
  end

  # An English EAC log of tracks this many sectors long.
  defp eac_log(lengths, opts \\ []) do
    {rows, _} =
      Enum.map_reduce(Enum.with_index(lengths, 1), 0, fn {len, n}, start ->
        {"       #{n}  |  0:00.00 |  0:00.10 |  #{start}  |  #{start + len - 1}", start + len}
      end)

    tracks =
      for {_, n} <- Enum.with_index(lengths, 1) do
        copy = if n == opts[:bad_track], do: "22222222", else: "11111111"

        """
        Track  #{n}

             Filename C:\\Rips\\#{String.pad_leading("#{n}", 2, "0")} - Track.wav

             Test CRC 11111111
             Copy CRC #{copy}
             Copy OK
        """
      end

    """
    Exact Audio Copy V1.0 beta 4 from 7. December 2014

    EAC extraction logfile from 7. April 2018, 1:03

    Used drive  : TEST DRIVE   Adapter: 1  ID: 0

    Read mode               : Secure
    Read offset correction                      : 6

    TOC of the extracted CD

         Track |   Start  |  Length  | Start sector | End sector
        ---------------------------------------------------------
    #{Enum.join(rows, "\n")}

    #{Enum.join(tracks, "\n")}
    No errors occurred

    End of status report
    """
  end

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    music = Path.join(dir, "music")
    folder = Path.join(music, @folder)

    # Two discs in one folder, as the Release's own files.
    for {disc, lengths} <- [{1, [10, 12]}, {2, [11, 13]}],
        {len, n} <- Enum.with_index(lengths, 1) do
      cd_flac!(Path.join(folder, "#{disc}-0#{n} Track.flac"), len, %{
        "artist" => "Shining",
        "album_artist" => "Shining",
        "album" => "Blackjazz",
        "title" => "Disc #{disc} track #{n}",
        "track" => "#{n}",
        "disc" => "#{disc}"
      })
    end

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: music})
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{folder: folder, release: Repo.get_by!(Release, title: "Blackjazz")}
  end

  defp file_id(disc, n) do
    Repo.one!(
      from f in AudioFile,
        where: like(f.relative_path, ^"%/#{disc}-0#{n} Track.flac"),
        select: f.id
    )
  end

  test "logs are placed on the disc they describe, whatever they're named",
       %{folder: folder, release: release} do
    # Named the other way round from what they describe.
    File.write!(Path.join(folder, "#{@folder} (2).log"), eac_log([10, 12]))
    File.write!(Path.join(folder, "#{@folder} (1).log"), eac_log([11, 13], bad_track: 2))
    File.write!(Path.join(folder, "other.log"), eac_log([40, 41]))
    File.write!(Path.join(folder, "notes.log"), "Ripped on my old laptop.\n")

    assert :ok = RipLogs.check(release.id)

    logs = Map.new(RipLogs.for_release(release.id), &{Path.basename(&1.path), &1})
    assert map_size(logs) == 3

    disc_one = logs["#{@folder} (2).log"]
    assert disc_one.disc_number == 1
    assert disc_one.signature == :unsigned
    assert disc_one.drive == "TEST DRIVE"
    assert disc_one.problems == []

    assert Enum.map(disc_one.tracks, & &1["audio_file_ids"]) == [[file_id(1, 1)], [file_id(1, 2)]]

    disc_two = logs["#{@folder} (1).log"]
    assert disc_two.disc_number == 2
    assert disc_two.problems == ["Track 2: Test and Copy CRCs differ"]

    assert %{disc_number: nil, unplaced: "It doesn't match any disc here"} = logs["other.log"]

    # Only the problem shows in Needs attention, and the file that couldn't be read.
    assert %{count: 1, examples: [%Release{title: "Blackjazz"}]} = RipLogs.attention()
    assert %{unread: 1, unread_examples: [%Release{title: "Blackjazz"}]} = RipLogs.attention()
    assert [{%Release{title: "Blackjazz"}, [path]}] = RipLogs.unread()
    assert Path.basename(path) == "notes.log"
  end

  test "logs saved as .txt or in a Logs folder are read; other text is ignored",
       %{folder: folder, release: release} do
    File.mkdir_p!(Path.join(folder, "Logs"))
    File.write!(Path.join(folder, "Logs/disc1.log"), eac_log([10, 12]))
    File.write!(Path.join(folder, "disc2.txt"), eac_log([11, 13]))
    File.write!(Path.join(folder, "notes.txt"), "Ripped on my old laptop.\n")

    assert :ok = RipLogs.check(release.id)

    assert [1, 2] ==
             RipLogs.for_release(release.id) |> Enum.map(& &1.disc_number) |> Enum.sort()

    assert RipLogs.unread() == []
  end

  test "the sweep reads logs when they appear or change, and not otherwise",
       %{folder: folder, release: release} do
    assert :ok = RipLogs.perform(%{"task" => "sweep"})
    assert RipLogs.for_release(release.id) == []

    log = Path.join(folder, "#{@folder}.log")
    File.write!(log, eac_log([10, 12]))
    assert :ok = RipLogs.perform(%{"task" => "sweep"})
    assert [%{disc_number: 1, problems: []} = first] = RipLogs.for_release(release.id)

    assert :ok = RipLogs.perform(%{"task" => "sweep"})
    assert [%{id: same}] = RipLogs.for_release(release.id)
    assert same == first.id

    File.write!(log, eac_log([10, 12], bad_track: 1))
    File.touch!(log, System.os_time(:second) + 5)
    assert :ok = RipLogs.perform(%{"task" => "sweep"})
    assert [%{problems: ["Track 1: Test and Copy CRCs differ"]}] = RipLogs.for_release(release.id)
  end

  test "a whole-disc rip is placed on the file as long as the disc", %{tmp_dir: dir} do
    image = cd_flac!(Path.join([dir, "image", "Disc.flac"]), 25, %{"album" => "Image"})

    log =
      eac_log([10, 15])
      |> String.replace(~r/\nTrack  1.*No errors occurred/s, """

      Range status and errors

      Selected range

           Filename C:\\Rips\\Disc.wav

           Copy CRC 33333333
           Copy OK

      No errors occurred
      """)

    assert {:ok, [session]} = Cantella.RipLogs.Parser.parse(log)
    assert session["range"]

    discs = [
      %{
        disc: 1,
        tracks: [
          %{
            number: 1,
            files: [
              %{id: "image", name: "Disc.flac", samples: Cantella.Media.FFprobe.samples(image)}
            ]
          }
        ]
      }
    ]

    assert %{disc: 1, session: %{"image" => %{"audio_file_ids" => ["image"]}}} =
             Cantella.RipLogs.Placement.place(session, discs)
  end

  # Overkill's Horrorscope: split from one file, its tracks are scanned
  # before they're catalogued, so a sweep straight after the scan finds
  # no Release for its log.
  test "logs are read again once new files are catalogued",
       %{folder: folder, release: release} do
    File.write!(Path.join(folder, "#{@folder} (1).log"), eac_log([10, 12]))
    assert :ok = RipLogs.check(release.id)
    assert [%{disc_number: 1}] = RipLogs.for_release(release.id)

    # The old files go and new ones of the same lengths appear, as a split
    # makes them; the log stays.
    for disc <- 1..2, n <- 1..2, do: File.rm!(Path.join(folder, "#{disc}-0#{n} Track.flac"))

    for {len, n} <- Enum.with_index([10, 12], 1) do
      cd_flac!(Path.join(folder, "0#{n} Split.flac"), len, %{
        "artist" => "Shining",
        "album_artist" => "Shining",
        "album" => "Blackjazz",
        "title" => "Track #{n}",
        "track" => "#{n}"
      })
    end

    root = Repo.one!(from r in Cantella.Library.StorageRoot, limit: 1)
    {:ok, _} = Library.start_scan(scope_fixture(:admin), root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    # The sweep queued by the scan runs before cataloguing.
    Oban.drain_queue(queue: :rip_logs)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :rip_logs)

    placed =
      Repo.all(from l in Cantella.RipLogs.Log, where: not is_nil(l.disc_number))
      |> Enum.map(&Path.basename(&1.path))

    assert "#{@folder} (1).log" in placed
  end
end
