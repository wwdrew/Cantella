defmodule Cantella.MusicBrainz.DiscIdsTest do
  # The contact is app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.MusicBrainzFixtures

  alias Cantella.MusicBrainz.DiscIds
  alias Cantella.RipLogs.Parser

  @fixtures Path.expand("../fixtures/rip_logs", __DIR__)
  @disc_id "wIouaFuUciVX2jtd_fY_U2gNtns-"

  setup do
    connect_musicbrainz()
    {:ok, [session]} = Parser.parse(File.read!(Path.join(@fixtures, "whipper-signed.log")))
    %{toc: session["toc"]}
  end

  defp release(id, media), do: %{"id" => id, "title" => "Album", "media" => media}

  test "an exact match names the releases and which of their discs it is", %{toc: toc} do
    stub_musicbrainz(fn conn ->
      assert conn.request_path == "/ws/2/discid/#{@disc_id}"
      params = Plug.Conn.fetch_query_params(conn).query_params

      assert params["toc"] ==
               "1 12 220662 150 19151 36911 56595 72049 91642 110143 124169 144001 162931 179863 200238"

      assert params["cdstubs"] == "no"

      Req.Test.json(conn, %{
        "id" => @disc_id,
        "releases" => [
          release("a", [
            %{"position" => 1, "discs" => [%{"id" => "other"}]},
            %{"position" => 2, "discs" => [%{"id" => @disc_id}]}
          ]),
          release("b", [%{"position" => 1, "discs" => [%{"id" => @disc_id}]}])
        ]
      })
    end)

    assert {:ok, %{disc_id: @disc_id, exact: true, releases: [a, b]}} = DiscIds.lookup(toc, nil)
    assert {a["id"], a["matched_media"]} == {"a", [2]}
    assert {b["id"], b["matched_media"]} == {"b", [1]}
  end

  test "a one-disc release isn't a reason to swap a link that holds both discs" do
    one_disc = %{"id" => "single", "media" => [%{"position" => 1}]}
    two_disc = %{details: %{"facts" => %{"tracks" => [%{"disc" => 1}, %{"disc" => 2}]}}}
    one_disc_link = %{details: %{"facts" => %{"tracks" => [%{"disc" => 1}]}}}

    assert DiscIds.covers_fewer_discs?(one_disc, two_disc, 2)
    refute DiscIds.covers_fewer_discs?(one_disc, one_disc_link, 2)
    refute DiscIds.covers_fewer_discs?(one_disc, two_disc, 1)
    refute DiscIds.covers_fewer_discs?(%{"id" => "x"}, two_disc, 2)
  end

  test "a near match by layout isn't exact", %{toc: toc} do
    stub_musicbrainz(fn conn ->
      Req.Test.json(conn, %{
        "release-count" => 1,
        "releases" => [release("c", [%{"position" => 1}])]
      })
    end)

    assert {:ok, %{exact: false, releases: [c]}} = DiscIds.lookup(toc, nil)
    assert c["matched_media"] == []
  end

  test "a disc MusicBrainz doesn't know", %{toc: toc} do
    stub_musicbrainz(fn conn ->
      conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{"error" => "Not found"})
    end)

    assert DiscIds.lookup(toc, nil) == {:error, :not_found}

    stub_musicbrainz(fn conn ->
      Req.Test.json(conn, %{"release-count" => 0, "releases" => []})
    end)

    assert DiscIds.lookup(toc, nil) == {:error, :not_found}
  end

  test "MusicBrainz not answering", %{toc: toc} do
    stub_musicbrainz(fn conn -> conn |> Plug.Conn.put_status(503) |> Req.Test.json(%{}) end)
    assert DiscIds.lookup(toc, nil) == {:error, :unavailable}
  end
end
