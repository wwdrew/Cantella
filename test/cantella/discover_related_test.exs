defmodule Cantella.DiscoverRelatedTest do
  # Tokens and contacts are app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures
  import Cantella.MusicBrainzFixtures
  import Cantella.LastFmFixtures
  import Cantella.DeezerFixtures
  import Cantella.TidalFixtures
  import Cantella.AppleMusicFixtures

  alias Cantella.{Discover, Library}
  alias Cantella.Catalogue.Artist
  alias Cantella.Discover.{Related, RelatedArtist}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    connect_musicbrainz()
    stub_musicbrainz()
    # Each source has its own tests below.
    Cantella.Settings.put("deezer_enabled", false)
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- [1, 2] do
      audio_file!(Path.join([dir, "blackjazz", "#{n}.flac"]),
        tags: %{
          "artist" => "Shining",
          "album_artist" => "Shining",
          "album" => "Blackjazz",
          "discogs" => "2131338",
          "MUSICBRAINZ_ALBUMARTISTID" => Cantella.MusicBrainzFixtures.shining(),
          "title" => "T#{n}",
          "track" => "#{n}"
        },
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    drain()

    %{editor: scope_fixture(:editor), shining: Repo.get_by!(Artist, name: "Shining")}
  end

  defp drain do
    for _ <- 1..3 do
      Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)
      Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)
    end
  end

  defp artist!(name),
    do: Repo.insert!(%Artist{name: name, name_key: Cantella.Catalogue.key(name)})

  defp related(scope, show \\ :all) do
    {:ok, related} = Discover.related(scope, show)

    for r <- related,
        do: {r.name, r.count, Enum.map(r.reasons, &{&1.relation, &1.artist.name, &1.sources})}
  end

  test "a refresh finds each source's related artists, each listed once", %{editor: editor} do
    assert related(editor) == [
             {"Ihsahn", 1,
              [
                {"collaborator", "Shining", ["musicbrainz"]},
                {"similar", "Shining", ["listenbrainz"]}
              ]},
             {"Jaga Jazzist", 1, [{"similar", "Shining", ["listenbrainz"]}]},
             {"Jørgen Munkeby", 1, [{"member", "Shining", ["discogs", "musicbrainz"]}]},
             {"Torstein Lofthus", 1, [{"member", "Shining", ["discogs"]}]}
           ]

    assert Enum.map(related(editor, :similar), &elem(&1, 0)) == ["Ihsahn", "Jaga Jazzist"]

    assert Enum.map(related(editor, :relationships), &elem(&1, 0)) ==
             ["Ihsahn", "Jørgen Munkeby", "Torstein Lofthus"]
  end

  describe "ListenBrainz" do
    test "turned off, its similar artists aren't shown", %{editor: editor} do
      assert {:error, :unauthorized} = Cantella.ListenBrainz.set_enabled(editor, false)

      :ok = Cantella.ListenBrainz.set_enabled(scope_fixture(:admin), false)
      assert related(editor, :similar) == []
      refute Cantella.ListenBrainz.status().enabled
    end

    test "turned off, it isn't asked", %{shining: shining} do
      :ok = Cantella.ListenBrainz.set_enabled(scope_fixture(:admin), false)
      stub_listenbrainz(fn _conn -> flunk("ListenBrainz was asked") end)
      :ok = Related.fetch(shining.id, "musicbrainz")
    end

    test "not answering, the similar artists from last time stay", %{
      editor: editor,
      shining: shining
    } do
      stub_listenbrainz(&Plug.Conn.send_resp(&1, 503, ""))
      :ok = Related.fetch(shining.id, "musicbrainz")

      assert Enum.map(related(editor, :similar), &elem(&1, 0)) == ["Ihsahn", "Jaga Jazzist"]
      assert Cantella.ListenBrainz.status().failing_since
    end
  end

  test "those more of your artists point to come first", %{editor: editor} do
    other = artist!("Jaga Jazzist")

    :ok =
      Related.store(other.id, "discogs", [
        %{relation: "member_of", name: "Torstein Lofthus", discogs_id: "124", mbid: nil}
      ])

    assert [{"Torstein Lofthus", 2, reasons} | _] = related(editor)
    assert {"member_of", "Jaga Jazzist", ["discogs"]} in reasons
  end

  test "an artist in the library isn't suggested", %{editor: editor} do
    artist!("Ihsahn")
    refute Enum.any?(related(editor), &(elem(&1, 0) == "Ihsahn"))
  end

  test "Not interested takes an artist out for that User", %{editor: editor} do
    :ok = Discover.dismiss_artist(editor, "Jørgen Munkeby")
    refute Enum.any?(related(editor), &(elem(&1, 0) == "Jørgen Munkeby"))
    assert Enum.any?(related(scope_fixture(:editor)), &(elem(&1, 0) == "Jørgen Munkeby"))

    assert {:error, :unauthorized} = Discover.dismiss_artist(scope_fixture(:viewer), "Ihsahn")
  end

  test "artists fetched before related artists were get them, behind other work", %{
    editor: editor
  } do
    Repo.delete_all(RelatedArtist)
    Repo.update_all(Cantella.Discogs.Discography, set: [related_at: nil])
    Repo.update_all(Cantella.MusicBrainz.Discography, set: [related_at: nil])
    assert related(editor) == []

    :ok = Related.queue_due("discogs")
    :ok = Related.queue_due("musicbrainz")
    drain()

    assert length(related(editor)) == 4
  end

  describe "Last.fm" do
    setup do
      connect_lastfm()
      stub_lastfm()
    end

    test "asked by MusicBrainz ID, its similar artists join the others", %{
      editor: editor,
      shining: shining
    } do
      :ok = Related.fetch(shining.id, "musicbrainz")

      assert [
               {"Ihsahn", 1, _},
               {"Jaga Jazzist", 1, [{"similar", "Shining", ["lastfm", "listenbrainz"]}]},
               {"Motorpsycho", 1, [{"similar", "Shining", ["lastfm"]}]}
             ] = related(editor, :similar)

      assert Cantella.LastFm.status().last_ok_at
    end

    test "asked by name for an artist not on MusicBrainz", %{editor: editor, shining: shining} do
      Repo.delete_all(
        from l in Cantella.ExternalLink,
          where: l.subject_type == "artist" and l.source == "musicbrainz"
      )

      :ok = Related.fetch(shining.id, "discogs")
      assert "Motorpsycho" in Enum.map(related(editor, :similar), &elem(&1, 0))
    end

    test "an error it doesn't explain is a refusal; a busy one isn't", %{shining: shining} do
      stub_lastfm(&Req.Test.json(&1, %{"error" => 29, "message" => "Rate limit exceeded"}))
      :ok = Related.fetch(shining.id, "musicbrainz")
      refute Cantella.LastFm.status().refused
      assert Cantella.LastFm.status().failing_since

      # As a key without Pro may be answered from December 2026.
      stub_lastfm(&(&1 |> Plug.Conn.put_status(403) |> Req.Test.json(%{"error" => 99})))
      :ok = Related.fetch(shining.id, "musicbrainz")
      assert Cantella.LastFm.status().refused
    end

    test "a refused key is flagged for Admins, and Last.fm isn't asked again", %{
      shining: shining
    } do
      stub_lastfm(&Req.Test.json(&1, %{"error" => 10, "message" => "Invalid API key"}))
      :ok = Related.fetch(shining.id, "musicbrainz")

      assert Cantella.LastFm.status().refused
      assert %{refused: true} = Cantella.LastFm.attention(scope_fixture(:admin))
      assert %{refused: false} = Cantella.LastFm.attention(scope_fixture(:editor))

      stub_lastfm(fn _conn -> flunk("Last.fm was asked") end)
      :ok = Related.fetch(shining.id, "musicbrainz")

      # A restart forgets it: the key may have changed.
      :ok = Cantella.LastFm.connect()
      refute Cantella.LastFm.status().refused
    end
  end

  describe "Deezer" do
    setup do
      Cantella.Settings.put("deezer_enabled", true)
    end

    test "found through MusicBrainz's link, its related artists are similar ones", %{
      editor: editor,
      shining: shining
    } do
      me = self()

      stub_deezer(fn conn ->
        send(me, {:deezer, conn.request_path})
        Cantella.DeezerFixtures.answer(conn)
      end)

      :ok = Related.fetch(shining.id, "musicbrainz")

      assert_received {:deezer, "/artist/1001/related"}
      refute_received {:deezer, "/search/artist"}

      assert {"Elephant9", 1, [{"similar", "Shining", ["deezer"]}]} in related(editor, :similar)

      assert {"Jaga Jazzist", 1, [{"similar", "Shining", ["deezer", "listenbrainz"]}]} in related(
               editor,
               :similar
             )

      assert Cantella.Deezer.status().last_ok_at
    end

    test "without a link, found by an exact name match", %{editor: editor, shining: shining} do
      Repo.delete_all(
        from l in Cantella.ExternalLink,
          where: l.subject_type == "artist" and l.source == "musicbrainz"
      )

      :ok = Related.fetch(shining.id, "discogs")
      assert "Elephant9" in Enum.map(related(editor, :similar), &elem(&1, 0))
    end

    test "turned off, it isn't asked and its artists aren't shown", %{
      editor: editor,
      shining: shining
    } do
      :ok = Related.fetch(shining.id, "musicbrainz")
      assert {:error, :unauthorized} = Cantella.Deezer.set_enabled(editor, false)
      :ok = Cantella.Deezer.set_enabled(scope_fixture(:admin), false)
      refute "Elephant9" in Enum.map(related(editor, :similar), &elem(&1, 0))

      stub_deezer(fn _conn -> flunk("Deezer was asked") end)
      :ok = Related.fetch(shining.id, "musicbrainz")
    end
  end

  describe "TIDAL" do
    setup do
      connect_tidal()
      stub_tidal()
    end

    test "asked about artists MusicBrainz links to it, in the catalogue country", %{
      editor: editor,
      shining: shining
    } do
      me = self()

      stub_tidal(fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)
        send(me, {:tidal, conn.request_path, conn.query_params["countryCode"]})
        Cantella.TidalFixtures.answer(conn)
      end)

      :ok = Cantella.Discover.Similar.set_country(scope_fixture(:admin), "no")
      :ok = Related.fetch(shining.id, "musicbrainz")
      :ok = Related.fetch(shining.id, "musicbrainz")

      assert_received {:tidal, "/v2/artists/5005/relationships/similarArtists", "NO"}
      # The token is kept between requests.
      assert_received {:tidal, "/v1/oauth2/token", nil}
      refute_received {:tidal, "/v1/oauth2/token", nil}

      assert {"Motorpsycho", 1, [{"similar", "Shining", ["tidal"]}]} in related(editor, :similar)
    end

    test "an artist MusicBrainz doesn't link to TIDAL isn't looked up", %{shining: shining} do
      stub_musicbrainz(fn
        %Plug.Conn{request_path: "/ws/2/artist/" <> _} = conn ->
          Req.Test.json(conn, %{"relations" => []})

        conn ->
          Cantella.MusicBrainzFixtures.answer(conn)
      end)

      stub_tidal(fn _conn -> flunk("TIDAL was asked") end)
      :ok = Related.fetch(shining.id, "musicbrainz")
    end

    test "refused credentials are flagged for Admins, and TIDAL isn't asked again", %{
      shining: shining
    } do
      Application.put_env(:cantella, :tidal_client_secret, "wrong")
      :ok = Related.fetch(shining.id, "musicbrainz")

      assert Cantella.Tidal.status().refused
      assert %{refused: true} = Cantella.Tidal.attention(scope_fixture(:admin))

      stub_tidal(fn _conn -> flunk("TIDAL was asked") end)
      :ok = Related.fetch(shining.id, "musicbrainz")
    end

    test "the catalogue country takes only a two-letter code, from an Admin" do
      assert {:error, :invalid} =
               Cantella.Discover.Similar.set_country(scope_fixture(:admin), "Norway")

      assert {:error, :unauthorized} =
               Cantella.Discover.Similar.set_country(scope_fixture(:editor), "NO")

      assert Cantella.Discover.Similar.country() == "US"
    end
  end

  describe "Apple Music" do
    setup do
      connect_apple_music()
      stub_apple_music()
      :ok
    end

    test "found through MusicBrainz's link, its similar-artists view is used", %{
      editor: editor,
      shining: shining
    } do
      :ok = Related.fetch(shining.id, "musicbrainz")

      assert {"Elephant9", 1, [{"similar", "Shining", ["apple_music"]}]} in related(
               editor,
               :similar
             )

      assert Cantella.AppleMusic.status().last_ok_at
    end

    test "without a link, found by an exact name match", %{editor: editor, shining: shining} do
      Repo.delete_all(
        from l in Cantella.ExternalLink,
          where: l.subject_type == "artist" and l.source == "musicbrainz"
      )

      :ok = Related.fetch(shining.id, "discogs")
      assert "Elephant9" in Enum.map(related(editor, :similar), &elem(&1, 0))
    end

    test "a key pasted on one line still signs", %{editor: editor, shining: shining} do
      connect_apple_music(escaped: true)
      :ok = Related.fetch(shining.id, "musicbrainz")
      assert "Elephant9" in Enum.map(related(editor, :similar), &elem(&1, 0))
    end

    test "a token Apple turns down is flagged for Admins", %{shining: shining} do
      # Apple knows another key than the one the token is signed with.
      :persistent_term.put(
        {Cantella.AppleMusicFixtures, :key},
        :public_key.generate_key({:namedCurve, :secp256r1})
      )

      :ok = Related.fetch(shining.id, "musicbrainz")
      assert Cantella.AppleMusic.status().refused
      assert %{refused: true} = Cantella.AppleMusic.attention(scope_fixture(:admin))
    end
  end
end
