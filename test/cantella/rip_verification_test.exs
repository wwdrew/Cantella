defmodule Cantella.RipVerificationTest do
  # Scans and decodes real FLACs made with ffmpeg.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures

  alias Cantella.{Library, Repo, RipLogs}
  alias Cantella.Catalogue.Release
  alias Cantella.Library.AudioFile
  alias Cantella.RipLogs.Checksums

  @moduletag :tmp_dir

  # Long enough for CTDB's exclusions (two strides at the end) and its
  # offset search, as every real CD track is.
  @lengths [30, 25, 40]

  defp pcm(sectors), do: :crypto.strong_rand_bytes(sectors * 588 * 4)

  defp flac!(path, pcm, tags) do
    File.mkdir_p!(Path.dirname(path))
    raw = path <> ".raw"
    File.write!(raw, pcm)
    metadata = Enum.flat_map(tags, fn {k, v} -> ["-metadata", "#{k}=#{v}"] end)
    args = ~w(-nostdin -v error -y -f s16le -ar 44100 -ac 2 -i) ++ [raw] ++ metadata ++ [path]
    {_, 0} = System.cmd("ffmpeg", args, stderr_to_stdout: true)
    File.rm!(raw)
  end

  # An XLD log giving each track's checksums, as XLD would compute them.
  defp xld_log(pcms) do
    total = length(pcms)

    {rows, _} =
      Enum.map_reduce(Enum.with_index(pcms, 1), 0, fn {pcm, n}, start ->
        len = div(byte_size(pcm), 2352)
        {"       #{n}  | 00:00:00 | 00:00:10 |  #{start}  |  #{start + len - 1}", start + len}
      end)

    tracks =
      for {pcm, n} <- Enum.with_index(pcms, 1) do
        sums =
          Checksums.new(div(byte_size(pcm), 4), n == 1, n == total)
          |> Checksums.update(pcm)
          |> Checksums.finish()

        """
        Track #{String.pad_leading("#{n}", 2, "0")}
            Filename : /rips/#{n}.flac

            CRC32 hash               : #{sums["crc"]}
            AccurateRip v1 signature : #{sums["ar_v1"]}
            AccurateRip v2 signature : #{sums["ar_v2"]}
        """
      end

    """
    X Lossless Decoder version 20161007 (149.3)

    XLD extraction logfile from 2017-04-06 13:22:38 -0400

    Used drive : TEST DRIVE

    Ripper mode             : XLD Secure Ripper
    Read offset correction  : 6

    TOC of the extracted CD
         Track |   Start  |  Length  | Start sector | End sector
        ---------------------------------------------------------
    #{Enum.join(rows, "\n")}

    #{Enum.join(tracks, "\n")}
    """
  end

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    music = Path.join(dir, "music")
    folder = Path.join(music, "Shining - Blackjazz [IOGMAR 016]")
    pcms = Enum.map(@lengths, &pcm/1)

    for {pcm, n} <- Enum.with_index(pcms, 1) do
      flac!(Path.join(folder, "0#{n}.flac"), pcm, %{
        "artist" => "Shining",
        "album" => "Blackjazz",
        "title" => "Track #{n}",
        "track" => "#{n}"
      })
    end

    File.write!(Path.join(folder, "Shining - Blackjazz [IOGMAR 016].log"), xld_log(pcms))

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: music})
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{
      admin: admin,
      root: root,
      folder: folder,
      pcms: pcms,
      release: Repo.get_by!(Release, title: "Blackjazz")
    }
  end

  test "AccurateRip and CTDB: accurate where other rips agree, and where none does",
       %{release: release, pcms: pcms} do
    disc = pcms |> Enum.map(&div(byte_size(&1), 4)) |> Enum.sum()

    sums =
      for {pcm, n} <- Enum.with_index(pcms, 1) do
        Checksums.new(div(byte_size(pcm), 4), n == 1, n == 3, disc)
        |> Checksums.update(pcm)
        |> Checksums.finish()
      end

    # Everyone else's track 3 differs from this one.
    ar =
      for {s, n} <- Enum.with_index(sums, 1),
          do: if(n == 3, do: 0xBAD, else: String.to_integer(s["ar_v2"], 16))

    ctdb =
      for {s, n} <- Enum.with_index(sums, 1), do: if(n == 3, do: "0BADBAD0", else: s["ctdb_crc"])

    Req.Test.stub(Cantella.RipLogs.Databases, fn conn ->
      case conn.host do
        "www.accuraterip.com" ->
          body =
            <<3, 0::32, 0::32, 0::32>> <>
              for(crc <- ar, into: <<>>, do: <<87, crc::little-32, 0::32>>)

          Plug.Conn.send_resp(conn, 200, body)

        "db.cue.tools" ->
          Plug.Conn.send_resp(
            conn,
            200,
            ~s(<ctdb><entry confidence="112" stride="5880" trackcrcs="#{Enum.join(ctdb, " ")}" /></ctdb>)
          )
      end
    end)

    :ok = RipLogs.check(release.id)
    Oban.drain_queue(queue: :rip_verify)
    assert %{failure: 0} = Oban.drain_queue(queue: :rip_logs)

    [log] = RipLogs.for_release(release.id)
    verdicts = RipLogs.verifications(release.id)
    lookups = RipLogs.lookups(release.id)

    results =
      for track <- log.tracks do
        RipLogs.accuracy(log, track, verdicts[hd(track["audio_file_ids"])], lookups)
      end

    assert [
             %{verdict: :accurate, accuraterip: 87, ctdb: 112},
             %{verdict: :accurate, accuraterip: 87, ctdb: 112},
             %{verdict: :disagrees, accuraterip: :disagrees, ctdb: :disagrees}
           ] = results

    assert %{disagreements: 1} = RipLogs.attention()
    assert [{%Release{title: "Blackjazz"}, [v]}] = RipLogs.disagreements()
    assert v.audio_file_id == file(3).id

    # Answered recently: not asked again.
    Req.Test.stub(Cantella.RipLogs.Databases, fn _ -> flunk("asked again") end)
    :ok = RipLogs.perform(%{"task" => "lookup", "release_id" => release.id})
  end

  test "a CTDB entry ripped at another drive offset still agrees", %{
    release: release,
    pcms: pcms
  } do
    alias Cantella.RipLogs.OffsetSearch

    tracks =
      for pcm <- pcms do
        OffsetSearch.new(div(byte_size(pcm), 4))
        |> OffsetSearch.update(pcm)
        |> OffsetSearch.finish()
      end

    theirs = OffsetSearch.shifted(tracks, -6)

    Req.Test.stub(Cantella.RipLogs.Databases, fn conn ->
      case conn.host do
        "www.accuraterip.com" ->
          Plug.Conn.send_resp(conn, 404, "")

        "db.cue.tools" ->
          Plug.Conn.send_resp(
            conn,
            200,
            ~s(<ctdb><entry confidence="4" stride="5880" trackcrcs="#{Enum.join(theirs, " ")}" /></ctdb>)
          )
      end
    end)

    :ok = RipLogs.check(release.id)
    Oban.drain_queue(queue: :rip_verify)
    Oban.drain_queue(queue: :rip_logs)

    [log] = RipLogs.for_release(release.id)
    verdicts = RipLogs.verifications(release.id)
    lookups = RipLogs.lookups(release.id)

    for track <- log.tracks do
      assert %{verdict: :accurate, ctdb: 4, ctdb_offset: -6} =
               RipLogs.accuracy(log, track, verdicts[hd(track["audio_file_ids"])], lookups)
    end

    assert %{disagreements: 0} = RipLogs.attention()
  end

  test "a database switched off isn't asked", %{admin: admin, release: release} do
    :ok = RipLogs.set_database(admin, "accuraterip", false)

    Req.Test.stub(Cantella.RipLogs.Databases, fn conn ->
      assert conn.host == "db.cue.tools"
      Plug.Conn.send_resp(conn, 200, "<ctdb></ctdb>")
    end)

    :ok = RipLogs.check(release.id)
    Oban.drain_queue(queue: :rip_verify)
    Oban.drain_queue(queue: :rip_logs)

    assert [%{accuraterip: %{"status" => "off"}, ctdb: %{"status" => "not_found"}}] =
             Map.values(RipLogs.lookups(release.id))
  end

  defp file(n),
    do: Repo.one!(from f in AudioFile, where: like(f.relative_path, ^"%/0#{n}.flac"))

  defp rescan(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
  end

  test "each file matches its log: CRC32 and AccurateRip, first and last tracks too",
       %{release: release} do
    :ok = RipLogs.check(release.id)
    assert %{success: 1} = Oban.drain_queue(queue: :rip_verify)

    verdicts = RipLogs.verifications(release.id)
    assert map_size(verdicts) == 3

    for n <- 1..3 do
      v = verdicts[file(n).id]
      assert v.verdict == :matches
      assert [%{"matches" => true, "expected" => expected}] = v.comparisons
      assert Map.keys(expected) |> Enum.sort() == ["ar_v1", "ar_v2", "crc"]
      assert v.rip_log_id
    end

    assert %{mismatches: 0} = RipLogs.attention()
  end

  test "retagging doesn't matter; changed audio is a Mismatch",
       %{admin: admin, root: root, folder: folder, release: release} do
    :ok = RipLogs.check(release.id)
    Oban.drain_queue(queue: :rip_verify)

    # New tags, same audio.
    Cantella.AudioFixtures.edit_tags!(Path.join(folder, "01.flac"), %{"title" => "Retitled"})

    # Same length, different audio: bit rot, as far as the log can tell.
    flac!(Path.join(folder, "02.flac"), pcm(12), %{
      "artist" => "Shining",
      "album" => "Blackjazz",
      "title" => "Track 2",
      "track" => "2"
    })

    rescan(admin, root)
    assert {:error, :unauthorized} = RipLogs.verify_now(scope_fixture(:viewer), release.id)
    assert {:error, :unauthorized} = RipLogs.read_again(scope_fixture(:viewer), release.id)
    {:ok, _} = RipLogs.verify_now(admin, release.id)
    Oban.drain_queue(queue: :rip_verify)

    verdicts = RipLogs.verifications(release.id)
    assert verdicts[file(1).id].verdict == :matches
    assert verdicts[file(2).id].verdict == :mismatch
    assert verdicts[file(3).id].verdict == :matches

    assert %{mismatches: 1, mismatch_examples: [%Release{title: "Blackjazz"}]} =
             RipLogs.attention()

    assert [{%Release{}, [mismatch]}] = RipLogs.mismatches()
    assert mismatch.audio_file_id == file(2).id
  end

  test "a file isn't decoded again until its audio or its log changes", %{release: release} do
    :ok = RipLogs.check(release.id)
    Oban.drain_queue(queue: :rip_verify)
    before = RipLogs.verifications(release.id)

    # Read again, unchanged: the results stay, pointed at the new log row.
    :ok = RipLogs.check(release.id)
    Oban.drain_queue(queue: :rip_verify)
    [log] = RipLogs.for_release(release.id)

    for {id, v} <- RipLogs.verifications(release.id) do
      assert v.checked_at == before[id].checked_at
      assert v.rip_log_id == log.id
    end
  end

  test "not CD audio can't be checked" do
    file = %AudioFile{sample_rate: 96_000, channels: 2, bit_depth: 24}

    assert %{verdict: :unverifiable, reason: "It isn't CD audio (16-bit, 44.1 kHz stereo)"} =
             Cantella.RipLogs.Verifier.verify(file, [])
  end

  # An EAC log of the whole disc ripped to one file: one CRC for it all.
  defp eac_range_log(pcms, crc) do
    {rows, _} =
      Enum.map_reduce(Enum.with_index(pcms, 1), 0, fn {pcm, n}, start ->
        len = div(byte_size(pcm), 2352)
        {"       #{n}  |  0:00.00 |  0:00.10 |  #{start}  |  #{start + len - 1}", start + len}
      end)

    """
    Exact Audio Copy V1.0 beta 4 from 7. December 2014

    EAC extraction logfile from 7. April 2018, 1:03

    Used drive  : TEST DRIVE   Adapter: 1  ID: 0

    Read mode               : Secure
    Read offset correction                      : 6
    Null samples used in CRC calculations       : Yes

    TOC of the extracted CD

         Track |   Start  |  Length  | Start sector | End sector
        ---------------------------------------------------------
    #{Enum.join(rows, "\n")}


    Range status and errors

    Selected range

         Filename C:\\Rips\\Disc.wav

         Test CRC #{crc}
         Copy CRC #{crc}
         Copy OK

    No errors occurred

    End of status report
    """
  end

  test "a whole-disc rip split into tracks matches when its files joined do",
       %{folder: folder, release: release, pcms: pcms} do
    log = Path.join(folder, "Shining - Blackjazz [IOGMAR 016].log")
    whole = :erlang.crc32(Enum.join(pcms)) |> Integer.to_string(16) |> String.pad_leading(8, "0")
    File.write!(log, eac_range_log(pcms, whole))

    :ok = RipLogs.check(release.id)
    assert [%{disc_number: 1, range: true} = placed] = RipLogs.for_release(release.id)
    assert placed.image["audio_file_ids"] == Enum.map(1..3, &file(&1).id)
    assert Enum.map(placed.tracks, & &1["position"]) == [1, 2, 3]

    Oban.drain_queue(queue: :rip_verify)
    verdicts = RipLogs.verifications(release.id)

    for n <- 1..3 do
      assert %{verdict: :matches, comparisons: [_, _]} = verdicts[file(n).id]
    end

    # One CRC for the whole disc: if it differs, no file can be trusted.
    File.write!(log, eac_range_log(pcms, "0BADBAD0"))
    File.touch!(log, System.os_time(:second) + 5)
    :ok = RipLogs.check(release.id)
    Oban.drain_queue(queue: :rip_verify)
    verdicts = RipLogs.verifications(release.id)
    assert Enum.all?(1..3, &(verdicts[file(&1).id].verdict == :mismatch))
  end
end
