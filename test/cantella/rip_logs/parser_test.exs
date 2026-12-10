defmodule Cantella.RipLogs.ParserTest do
  use ExUnit.Case, async: true

  alias Cantella.RipLogs.{Parser, Signature}

  @fixtures Path.expand("../../fixtures/rip_logs", __DIR__)

  defp parse!(name) do
    {:ok, sessions} = Parser.parse(File.read!(Path.join(@fixtures, name)))
    sessions
  end

  describe "signatures, as the reference checkers judge them" do
    test "EAC: signed, edited, and appended re-rips each judged alone" do
      assert [%{"signature" => "signed"}] = parse!("eac-signed.log")
      assert [%{"signature" => "edited"}] = parse!("eac-edited.log")

      assert ~w(signed edited edited edited) ==
               Enum.map(parse!("eac-sessions.log"), & &1["signature"])
    end

    test "XLD and whipper" do
      assert [%{"signature" => "signed"}] = parse!("xld-signed.log")
      assert [%{"signature" => "edited"}] = parse!("xld-edited.log")
      assert [%{"signature" => "signed"}] = parse!("whipper-signed.log")
      assert [%{"signature" => "edited"}] = parse!("whipper-edited.log")
    end

    test "logs without a signature are unsigned" do
      assert Signature.xld("X Lossless Decoder version 20161007 (149.3)\n") == :unsigned
      assert Signature.whipper("Log created by: whipper 0.9.0\n") == :unsigned
      assert [{_, :unsigned}] = Signature.eac_sessions("Exact Audio Copy V1.0\n\nTrack  1\n")
    end
  end

  test "an English EAC log: the ripper, drive, table of contents and each track" do
    [log] = parse!("eac-signed.log")

    assert %{
             "ripper" => "EAC",
             "version" => "V1.0 beta 4",
             "language" => "en",
             "ripped_at" => "7. April 2018, 1:03",
             "drive" => "TSSTcorpCDDVDW SH-224DB",
             "read_offset" => 6,
             "secure" => true,
             "range" => false
           } = log

    assert length(log["toc"]) == 10
    assert hd(log["toc"]) == %{"track" => 1, "start" => 32, "end" => 15601}

    assert %{
             "number" => 1,
             "filename" => "01 - Natural Mystic.wav",
             "test_crc" => "13EFF443",
             "copy_crc" => "13EFF443",
             "ar_v2" => "95FE9C47",
             "accuraterip" => %{"status" => "accurate", "confidence" => 103, "version" => 2},
             "problems" => []
           } = hd(log["tracks"])
  end

  test "EAC in other languages is translated first" do
    [russian] = parse!("eac-russian.log")
    assert %{"language" => "ru", "read_offset" => 6, "secure" => true} = russian
    assert length(russian["tracks"]) == 13
    assert hd(russian["tracks"])["copy_crc"] == "A1B572A6"

    [japanese] = parse!("eac-japanese-range.log")
    assert %{"language" => "jp", "drive" => "HL-DT-STDVDRAM GH24NSB0", "range" => true} = japanese
    assert %{"filename" => "COCC-17064.wav", "copy_crc" => "D14CAB70"} = japanese["image"]
  end

  test "an aborted EAC track is a problem" do
    [first | _] = parse!("eac-aborted.log")
    assert Enum.any?(first["tracks"], &("Copy aborted" in &1["problems"]))
  end

  test "XLD and whipper: the checksums they computed, and what AccurateRip said" do
    [xld] = parse!("xld-signed.log")
    assert %{"ripper" => "XLD", "read_offset" => 667, "secure" => true} = xld

    assert %{
             "filename" => "01 I Love It (feat. Charli XCX).flac",
             "test_crc" => "F7630EF2",
             "copy_crc" => "F7630EF2",
             "ar_v1" => "27414024",
             "ar_v2" => "1522A844",
             "accuraterip" => %{"status" => "accurate", "confidence" => 8}
           } = hd(xld["tracks"])

    [whipper] = parse!("whipper-signed.log")
    assert %{"ripper" => "whipper", "version" => "0.9.0", "read_offset" => 6} = whipper
    assert length(whipper["toc"]) == 12
    assert %{"start" => 0, "end" => 19000} = hd(whipper["toc"])

    assert %{"copy_crc" => "ADDCC3B5", "ar_v1" => "76E259B3", "ar_v2" => "2AE8E1FD"} =
             hd(whipper["tracks"])
  end

  test "Test and Copy disagreeing, and XLD's read errors, are problems" do
    text = """
    X Lossless Decoder version 20161007 (149.3)

    Track 01
        Filename : /rips/01.flac

        CRC32 hash (test run)    : 11111111
        CRC32 hash               : 22222222
        Statistics
            Read error                           : 3
            Jitter error (maybe fixed)           : 9
            Damaged sector count                 : 0
    """

    assert {:ok, [%{"tracks" => [track]}]} = Parser.parse(text)
    assert track["problems"] == ["Test and Copy CRCs differ", "Read error: 3"]
  end

  test "a dBpoweramp log: its table of contents from each track's sectors, and each track" do
    [log] = parse!("dbpoweramp.log")

    assert %{
             "ripper" => "dBpoweramp",
             "version" => "15.1",
             "ripped_at" => "02 January 2015 13:05",
             "drive" => "ATAPI - iHAS122 C",
             "read_offset" => 6,
             "secure" => true,
             "range" => false,
             "signature" => "unsigned"
           } = log

    # "Ripped LBA 0 to 15846" stops short of 15846, where the next begins.
    assert log["toc"] == [
             %{"track" => 1, "start" => 0, "end" => 15845},
             %{"track" => 2, "start" => 15846, "end" => 37158},
             %{"track" => 3, "start" => 37159, "end" => 52313}
           ]

    assert [one, two, three] = log["tracks"]

    assert %{
             "number" => 1,
             "filename" => "01 Artist - One.flac",
             "test_crc" => nil,
             "copy_crc" => "E1A76D8D",
             "ar_v1" => nil,
             "ar_v2" => "6A4D9097",
             "accuraterip" => %{"status" => "accurate", "confidence" => 7, "version" => 2},
             "problems" => []
           } = one

    assert %{"accuraterip" => nil, "problems" => []} = two
    assert three["problems"] == ["Insecure  [Pass 1, Ultra 1 to 6]"]
  end

  test "other text files aren't logs" do
    assert Parser.parse("Ripped by me, enjoy!\n") == :not_a_log
    assert Parser.parse(<<0xFF, 0xD8, 0xFF, 0xE0>>) == :not_a_log
  end
end
