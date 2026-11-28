defmodule Cantella.Acquisition.ParsingTest do
  use ExUnit.Case, async: true

  alias Cantella.Acquisition.{DownloadClient, Quality, Torrent, Torznab}

  describe "Torznab" do
    test "reads items, their attributes and an indexer's error" do
      xml = """
      <?xml version="1.0"?>
      <rss version="2.0" xmlns:torznab="http://torznab.com/schemas/2015/feed">
        <channel>
          <item>
            <title>Shining - Blackjazz [FLAC]</title>
            <guid>https://tracker/1</guid>
            <link>http://prowlarr/1/download?id=a&amp;file=x</link>
            <comments>https://tracker/details/1</comments>
            <pubDate>Tue, 10 Nov 2026 10:00:00 +0100</pubDate>
            <torznab:attr name="category" value="3000" />
            <torznab:attr name="category" value="3040" />
            <torznab:attr name="size" value="312000000" />
            <torznab:attr name="seeders" value="12" />
            <torznab:attr name="peers" value="14" />
            <torznab:attr name="infohash" value="ABCDEF" />
          </item>
          <item><title>No link</title></item>
        </channel>
      </rss>
      """

      assert {:ok, [result]} = Torznab.parse(xml, "torrent")
      assert result.title == "Shining - Blackjazz [FLAC]"
      assert result.download_url == "http://prowlarr/1/download?id=a&file=x"
      assert result.info_url == "https://tracker/details/1"
      assert result.categories == [3000, 3040]
      assert result.size == 312_000_000
      assert {result.seeders, result.leechers} == {12, 2}
      assert result.info_hash == "abcdef"
      assert result.published_at == ~U[2026-11-10 09:00:00Z]

      assert {:error, "Request limit reached"} =
               Torznab.parse(
                 ~s(<error code="429" description="Request limit reached"/>),
                 "torrent"
               )

      assert {:error, _} = Torznab.parse("<html>Login</html>", "torrent")
    end

    test "ignores a DTD's entities" do
      xml = """
      <?xml version="1.0"?>
      <!DOCTYPE rss [<!ENTITY a "aaaaaaaaaa"><!ENTITY b "&a;&a;&a;&a;&a;">]>
      <rss><channel><item><title>x</title><link>http://p/1</link></item></channel></rss>
      """

      assert {:ok, [%{title: "x"}]} = Torznab.parse(xml, "torrent")
    end
  end

  test "a .torrent's info hash, and a magnet link's" do
    {bytes, hash} = Cantella.AcquisitionFixtures.torrent()
    assert Torrent.info_hash(bytes) == {:ok, hash}
    assert Torrent.info_hash("not a torrent") == :error

    hex = String.duplicate("ab", 20)
    assert Torrent.magnet_hash("magnet:?xt=urn:btih:#{String.upcase(hex)}&dn=x") == {:ok, hex}

    base32 = Base.encode32(Base.decode16!(hex, case: :lower))
    assert Torrent.magnet_hash("magnet:?xt=urn:btih:#{base32}") == {:ok, hex}
    assert Torrent.magnet_hash("magnet:?dn=x") == :error
  end

  test "what a title says about its quality" do
    label = &(&1 |> Quality.parse() |> Quality.label())

    assert label.("Shining - Blackjazz (2010) [FLAC] log cue") == "FLAC"
    assert label.("Shining - Blackjazz 24bit FLAC") == "FLAC 24-bit"
    assert label.("Shining - Blackjazz [FLAC 24-96]") == "FLAC 24-bit"
    assert label.("Shining - Blackjazz [MP3 320]") == "MP3 320"
    assert label.("Shining - Blackjazz (V0)") == "MP3 V0"
    assert label.("Shining - Blackjazz") == nil
    # Naming both, it doesn't say which it is.
    assert label.("REQ: Metal Church FLAC/320 Flood. Here's OverKill - Coverkill") == nil
    assert label.("Shining - Blackjazz FLAC + MP3 V0") == nil

    assert %{log: true, cue: true} = Quality.parse("Blackjazz [FLAC] log cue")
    assert %{log: false} = Quality.parse("Blackjazz catalogue")
  end

  test "what qBittorrent says about a torrent it was asked to add" do
    added? = &Cantella.Acquisition.Clients.QBittorrent.added?/1

    assert added?.("Ok.")
    refute added?.("Fails.")

    # v5 answers with counts.
    assert added?.(%{"success_count" => 1, "pending_count" => 0, "failure_count" => 0})
    assert added?.(%{"success_count" => 0, "pending_count" => 1, "failure_count" => 0})
    refute added?.(%{"success_count" => 0, "pending_count" => 0, "failure_count" => 1})
  end

  test "Remote Path Mappings: the longest that covers a path" do
    client = %DownloadClient{
      path_mappings: [
        %DownloadClient.PathMapping{remote: "/downloads/", local: "/mnt/downloads"},
        %DownloadClient.PathMapping{remote: "/downloads/music", local: "/music-in"}
      ]
    }

    assert DownloadClient.local_path(client, "/downloads/tv/x") == "/mnt/downloads/tv/x"

    assert DownloadClient.local_path(client, "/downloads/music/Blackjazz") ==
             "/music-in/Blackjazz"

    assert DownloadClient.local_path(client, "/downloads-other/x") == "/downloads-other/x"
    assert DownloadClient.local_path(client, "/downloads") == "/mnt/downloads"
  end
end
