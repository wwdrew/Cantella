defmodule Cantella.Acquisition.AddArtistTest do
  # Discogs' token and MusicBrainz's contact are app-wide config.
  use Cantella.DataCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  alias Cantella.{Catalogue, ExternalLink, Repo}
  alias Cantella.Acquisition.{AddArtist, ArtistSetting}
  alias Cantella.Catalogue.Artist

  @leprous "1e0b4bbb-cd52-41df-9fea-a3a56af0e2b5"

  setup do
    Cantella.DiscogsFixtures.connect_discogs()
    Cantella.MusicBrainzFixtures.connect_musicbrainz()

    Cantella.DiscogsFixtures.stub_discogs(fn
      %{request_path: "/database/search"} = conn ->
        Req.Test.json(conn, %{
          "results" => [
            %{
              "id" => 1_234_567,
              "title" => "Leprous",
              "thumb" => "https://i.discogs.com/leprous.jpg"
            },
            %{"id" => 272_635, "title" => "Shining (2)", "thumb" => ""}
          ]
        })

      conn ->
        Req.Test.json(conn, %{})
    end)

    Req.Test.stub(Cantella.MusicBrainz.Client, fn conn ->
      Req.Test.json(conn, %{
        "artists" => [
          %{
            "id" => @leprous,
            "name" => "Leprous",
            "type" => "Group",
            "country" => "NO",
            "disambiguation" => "Norwegian progressive metal",
            "life-span" => %{"begin" => "2001"}
          }
        ]
      })
    end)

    %{editor: Cantella.AccountsFixtures.scope_fixture(:editor)}
  end

  test "finds the artist on both sources", %{editor: editor} do
    {:ok, %{discogs: [leprous, shining], musicbrainz: [mb]}} = AddArtist.search(editor, "Leprous")

    assert {leprous.name, leprous.id, leprous.artist_id} == {"Leprous", "1234567", nil}
    assert shining.name == "Shining (2)"
    assert mb.detail == "Norwegian progressive metal · Group · NO · from 2001"
  end

  test "adds an artist with nothing in the library, kept, linked and Wanted as chosen", %{
    editor: editor
  } do
    {:ok, artist} =
      AddArtist.add(editor, %{source: "musicbrainz", id: @leprous, name: "Leprous"}, "all")

    assert %Artist{name: "Leprous", added_at: %DateTime{}} = artist
    assert artist.added_by_id == editor.user.id

    assert %ExternalLink{origin: :added, external_id: @leprous} =
             Cantella.MusicBrainz.linked("artist", artist.id)

    assert_enqueued(
      worker: Cantella.MusicBrainz.Worker,
      args: %{"task" => "discography", "artist_id" => artist.id}
    )

    assert %ArtistSetting{wanted_mode: "all"} = Repo.get(ArtistSetting, artist.id)

    # Kept with nothing in the library, and found as itself again.
    Catalogue.remove_orphans!()
    assert Repo.get(Artist, artist.id)

    {:ok, %{musicbrainz: [mb]}} = AddArtist.search(editor, "Leprous")
    assert mb.artist_id == artist.id

    assert {:ok, ^artist} =
             AddArtist.add(editor, %{source: "musicbrainz", id: @leprous, name: "Leprous"})

    :ok = AddArtist.remove(editor, artist)
    refute Repo.get(Artist, artist.id)
  end

  test "an artist of the same name already in the library is that Artist", %{editor: editor} do
    shining = Repo.insert!(%Artist{name: "Shining", name_key: "shining"})

    {:ok, added} =
      AddArtist.add(editor, %{source: "discogs", id: "272635", name: "Shining (2)"}, "none")

    assert added.id == shining.id

    assert %ExternalLink{origin: :added, external_id: "272635"} =
             Cantella.Discogs.linked("artist", shining.id)
  end

  test "Viewers can't", %{editor: _} do
    viewer = Cantella.AccountsFixtures.scope_fixture(:viewer)
    assert {:error, :unauthorized} = AddArtist.search(viewer, "Leprous")
  end
end
