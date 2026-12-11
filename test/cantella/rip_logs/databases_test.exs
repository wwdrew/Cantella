defmodule Cantella.RipLogs.DatabasesTest do
  use ExUnit.Case, async: true

  alias Cantella.RipLogs.{Accuracy, Checksums, Databases, Parser}

  @fixtures Path.expand("../../fixtures/rip_logs", __DIR__)

  defp toc!(name) do
    {:ok, [session]} = Parser.parse(File.read!(Path.join(@fixtures, name)))
    session["toc"]
  end

  describe "disc IDs, as the rippers wrote them" do
    test "AccurateRip's, as XLD logged it" do
      # "AccurateRip Summary (DiscID: 0018e137-011c0e52-cc0b210f)"
      assert Databases.accuraterip_path(toc!("xld-signed.log"), nil) ==
               "7/3/1/dBAR-015-0018e137-011c0e52-cc0b210f.bin"
    end

    test "freedb's, as whipper logged it" do
      # "CDDB Disc ID: ab0b7c0c"
      assert Databases.cddb_id(toc!("whipper-signed.log")) == 0xAB0B7C0C
    end

    test "MusicBrainz's, as whipper logged it" do
      # "MusicBrainz Disc ID: wIouaFuUciVX2jtd_fY_U2gNtns-", from the toc in its lookup URL
      toc = toc!("whipper-signed.log")

      assert Enum.join(Databases.musicbrainz_toc(toc, nil), "+") ==
               "1+12+220662+150+19151+36911+56595+72049+91642+110143+124169+144001+162931+179863+200238"

      assert Databases.musicbrainz_disc_id(toc, nil) == "wIouaFuUciVX2jtd_fY_U2gNtns-"

      assert Databases.musicbrainz_disc_id(toc!("whipper-edited.log"), nil) ==
               "wXcMD4BGh8KcpBCxKY.mfAfc_EY-"
    end

    test "MusicBrainz's for an enhanced CD: audio only, ending where the data session began" do
      toc = [
        %{"track" => 1, "start" => 0, "end" => 999},
        %{"track" => 2, "start" => 1000, "end" => 1999},
        %{"track" => 3, "start" => 13_400, "end" => 20_000}
      ]

      assert Databases.musicbrainz_toc(toc, 2) == [1, 2, 2150, 150, 1150]
    end

    test "an enhanced CD: the data track is marked for CTDB, and left out of AccurateRip's count" do
      toc = [
        %{"track" => 1, "start" => 0, "end" => 999},
        %{"track" => 2, "start" => 1000, "end" => 1999},
        %{"track" => 3, "start" => 13_400, "end" => 20_000}
      ]

      assert Databases.ctdb_toc(toc, 2) == ["0", "1000", "-13400", "20001"]
      assert Databases.accuraterip_path(toc, 2) =~ ~r"^./././dBAR-002-"
    end
  end

  test "AccurateRip's binary answer: each submission's checksums and confidences" do
    submission = fn crcs ->
      header = <<length(crcs), 1::little-32, 2::little-32, 3::little-32>>
      header <> for({crc, conf} <- crcs, into: <<>>, do: <<conf, crc::little-32, 0::32>>)
    end

    body = submission.([{0x0000ABCD, 12}, {0xDEADBEEF, 9}]) <> submission.([{0x1, 3}, {0x2, 0}])

    assert Databases.parse_accuraterip(body) == [
             [
               %{"crc" => "0000ABCD", "confidence" => 12},
               %{"crc" => "DEADBEEF", "confidence" => 9}
             ],
             [
               %{"crc" => "00000001", "confidence" => 3},
               %{"crc" => "00000002", "confidence" => 0}
             ]
           ]
  end

  test "CTDB's XML answer" do
    xml = """
    <?xml version="1.0" encoding="utf-8"?>
    <ctdb xmlns="http://db.cue.tools/ns/mmd-1.0#">
      <entry confidence="112" crc32="9a3b0c1d" id="1" npar="8" stride="5880" toc="0:1000:2000" trackcrcs="0000abcd deadbeef" />
    </ctdb>
    """

    assert Databases.parse_ctdb(xml) == [
             %{"confidence" => 112, "stride" => 5880, "track_crcs" => ["0000ABCD", "DEADBEEF"]}
           ]
  end

  test "asking: found, not known, or not answering" do
    toc = toc!("xld-signed.log")

    Req.Test.stub(Databases, fn conn ->
      case conn.host do
        "www.accuraterip.com" ->
          assert conn.request_path =~ "/accuraterip/7/3/1/dBAR-015-0018e137"
          assert [agent] = Plug.Conn.get_req_header(conn, "user-agent")
          assert agent =~ "Cantella/"
          Plug.Conn.send_resp(conn, 404, "")

        "db.cue.tools" ->
          assert conn.query_params["toc"] =~ ~r/^0:11680:/
          Plug.Conn.send_resp(conn, 503, "")
      end
    end)

    assert Databases.accuraterip(toc, nil) == {:error, :not_found}
    assert Databases.ctdb(toc, nil) == {:error, :unavailable}
  end

  describe "CTDB's track CRC" do
    @pcm :crypto.strong_rand_bytes(25 * 588 * 4)

    defp ctdb(first, last, disc) do
      Checksums.new(div(byte_size(@pcm), 4), first, last, disc)
      |> Checksums.update(@pcm)
      |> Checksums.finish()
      |> Map.fetch!("ctdb_crc")
    end

    defp crc(from, count),
      do:
        :erlang.crc32(binary_part(@pcm, from * 4, count * 4))
        |> Integer.to_string(16)
        |> String.pad_leading(8, "0")

    test "the whole of a middle track" do
      assert ctdb(false, false, nil) == crc(0, 25 * 588)
    end

    test "the first track leaves out ten sectors; the last, ten more than the disc's odd length" do
      assert ctdb(true, false, nil) == crc(5880, 15 * 588)
      disc = 100 * 588 + 7
      assert ctdb(false, true, disc) == crc(0, 25 * 588 - 5880 - 7)
    end
  end

  describe "whether other rips agree" do
    @computed %{"ar_v1" => "11111111", "ar_v2" => "22222222", "ctdb_crc" => "33333333"}

    defp lookup(ar, ctdb), do: %{accuraterip: ar, ctdb: ctdb}

    test "accurate: the best confidence of each database's matching submissions" do
      ar = %{
        "status" => "found",
        "submissions" => [
          [%{"crc" => "AAAAAAAA", "confidence" => 50}, %{"crc" => "22222222", "confidence" => 7}],
          [%{"crc" => "BBBBBBBB", "confidence" => 2}, %{"crc" => "11111111", "confidence" => 31}]
        ]
      }

      ctdb = %{
        "status" => "found",
        "entries" => [%{"stride" => 5880, "confidence" => 112, "track_crcs" => ["X", "33333333"]}]
      }

      assert %{verdict: :accurate, accuraterip: 31, ctdb: 112} =
               Accuracy.track(@computed, 2, 2, lookup(ar, ctdb))
    end

    test "CTDB at another drive offset: the shifted CRC found by the search matches" do
      ctdb = %{
        "status" => "found",
        "entries" => [%{"stride" => 5880, "confidence" => 4, "track_crcs" => ["X", "44444444"]}]
      }

      shifted = Map.put(@computed, "ctdb_shifted", [%{"offset" => -6, "crc" => "44444444"}])

      assert %{verdict: :accurate, ctdb: 4, ctdb_offset: -6} =
               Accuracy.track(shifted, 2, 2, lookup(%{"status" => "not_found"}, ctdb))

      assert %{ctdb: :disagrees} =
               Accuracy.track(@computed, 2, 2, lookup(%{"status" => "not_found"}, ctdb))
    end

    test "a known pressing no submission matches disagrees; an unknown one isn't a problem" do
      ar = %{"status" => "found", "submissions" => [[%{"crc" => "AAAAAAAA", "confidence" => 50}]]}

      assert %{verdict: :disagrees} =
               Accuracy.track(@computed, 1, 1, lookup(ar, %{"status" => "not_found"}))

      assert %{verdict: :not_found} =
               Accuracy.track(
                 @computed,
                 1,
                 1,
                 lookup(%{"status" => "not_found"}, %{"status" => "off"})
               )

      assert %{verdict: nil} =
               Accuracy.track(
                 @computed,
                 1,
                 1,
                 lookup(%{"status" => "unavailable"}, %{"status" => "not_found"})
               )
    end
  end
end
