defmodule Cantella.TracklistsTest do
  # Tokens and contacts are app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.DiscogsFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.Catalogue.Tracklists
  alias Cantella.Discogs.Item

  @mbid "0ed8a922-d124-34b0-bb6b-5489dd5de388"

  setup do
    connect_discogs()
    connect_musicbrainz()
    me = self()

    stub_discogs(fn
      %Plug.Conn{request_path: "/releases/210421"} = conn ->
        send(me, :discogs)

        Req.Test.json(conn, %{
          "tracklist" => [
            %{
              "position" => "A1",
              "title" => "Already Yours",
              "duration" => "",
              "type_" => "track"
            },
            %{"position" => "", "title" => "Side B", "type_" => "heading"},
            %{"position" => "B1", "title" => "Ice That Melts The Tips", "duration" => ""}
          ]
        })

      conn ->
        Cantella.DiscogsFixtures.answer(conn)
    end)

    stub_musicbrainz(fn
      %Plug.Conn{request_path: "/ws/2/release"} = conn ->
        send(me, :musicbrainz)
        conn = Plug.Conn.fetch_query_params(conn)
        assert conn.query_params["release-group"] == @mbid

        Req.Test.json(conn, %{
          "releases" => [
            %{
              "date" => "1992-03-09",
              "media" => [
                %{
                  "tracks" => [
                    %{"number" => "1", "title" => "Already Yours", "length" => 222_000},
                    %{"number" => "2", "title" => "Horror Head", "length" => 300_000}
                  ]
                }
              ]
            }
          ]
        })

      conn ->
        Cantella.MusicBrainzFixtures.answer(conn)
    end)

    :ok
  end

  defp master, do: %Item{item_type: "master", discogs_id: "2868", main_release_id: "210421"}

  test "from Discogs when it has times; else MusicBrainz, which does; kept after" do
    keys = [{"master", "2868"}, {"release-group", @mbid}]

    # Discogs's list has no lengths: MusicBrainz's is used.
    assert {:ok, [%{"title" => "Already Yours", "length_ms" => 222_000}, _]} =
             Tracklists.for_item(master(), keys)

    assert_received :discogs
    assert_received :musicbrainz

    # Kept: not asked again.
    assert {:ok, [_, _]} = Tracklists.for_item(master(), keys)
    refute_received :discogs
    refute_received :musicbrainz
  end

  test "Discogs alone, headings left out, sides as positions" do
    assert {:ok, [%{"position" => "A1", "disc" => 1}, %{"position" => "B1"}]} =
             Tracklists.for_item(master(), [{"master", "2868"}])
  end
end
