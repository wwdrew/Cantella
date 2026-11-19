defmodule Cantella.DiscoverRelatedTest do
  # Tokens and contacts are app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.{Discover, Library}
  alias Cantella.Catalogue.Artist
  alias Cantella.Discover.{Related, RelatedArtist}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    connect_musicbrainz()
    stub_musicbrainz()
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
end
