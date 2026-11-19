defmodule Cantella.CollaborationsTest do
  # MusicBrainz's contact is app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.{Catalogue, Repo}
  alias Cantella.Catalogue.{Artist, Collaborations, Release}
  alias Cantella.Library.{AudioFile, StorageRoot}

  setup do
    root =
      Repo.insert!(%StorageRoot{
        name: "Music #{System.unique_integer([:positive])}",
        path: "/music/#{System.unique_integer([:positive])}"
      })

    file = fn path, tags ->
      Repo.insert!(%AudioFile{
        storage_root_id: root.id,
        relative_path: path,
        format: :flac,
        size: 1,
        mtime: DateTime.utc_now(:second),
        last_seen_at: DateTime.utc_now(),
        inspected_at: DateTime.utc_now(:second),
        duration_ms: 185_000,
        tags: Map.new(tags, fn {k, v} -> {k, List.wrap(v)} end)
      })
    end

    spawn = %{"ALBUM" => "Spawn The Album", "COMPILATION" => "1", "DATE" => "1997"}

    file.(
      "Spawn/01.flac",
      Map.merge(spawn, %{
        "ARTIST" => "Korn & The Dust Brothers",
        "TRACKNUMBER" => "1",
        "TITLE" => "Kick the P.A."
      })
    )

    file.(
      "Spawn/02.flac",
      Map.merge(spawn, %{
        "ARTIST" => "Simon & Garfunkel",
        "TRACKNUMBER" => "2",
        "TITLE" => "The Boxer"
      })
    )

    file.(
      "Spawn/03.flac",
      Map.merge(spawn, %{
        "ARTIST" => "Metallica & DJ Spooky",
        "ARTISTS" => ["Metallica", "DJ Spooky"],
        "TRACKNUMBER" => "3",
        "TITLE" => "For Whom the Bell Tolls"
      })
    )

    file.(
      "Spawn/04.flac",
      Map.merge(spawn, %{
        "ARTIST" => "Nobody & Somebody",
        "TRACKNUMBER" => "4",
        "TITLE" => "Who"
      })
    )

    :ok = Catalogue.perform_cataloguing(root.id)

    connect_musicbrainz()

    # MusicBrainz knows these artists by exactly these names.
    known = ["Korn", "The Dust Brothers", "Simon & Garfunkel", "Metallica", "DJ Spooky", "Nobody"]

    stub_musicbrainz(fn
      %Plug.Conn{request_path: "/ws/2/artist"} = conn ->
        conn = Plug.Conn.fetch_query_params(conn)
        [_, name] = Regex.run(~r/^artist:"(.*)"$/, conn.query_params["query"])
        found = for k <- known, k == name, do: %{"name" => k, "score" => 100}
        Req.Test.json(conn, %{"artists" => found})

      conn ->
        Cantella.MusicBrainzFixtures.answer(conn)
    end)

    %{editor: scope_fixture(:editor)}
  end

  defp artist(name), do: Repo.get_by(Artist, name: name)

  defp listed do
    Repo.all(Catalogue.listed_artists()) |> Enum.map(& &1.name) |> Enum.sort()
  end

  test "a name's parts are what its joins separate" do
    assert Collaborations.parts("Korn & The Dust Brothers") == ["Korn", "The Dust Brothers"]
    assert Collaborations.parts("Tom Morello feat. Prodigy") == ["Tom Morello", "Prodigy"]
    assert Collaborations.parts("Shining") == nil
  end

  test "splits by the files' tags, then by MusicBrainz, keeping real names whole", %{
    editor: editor
  } do
    :ok = Collaborations.decide_all()

    # From the tags.
    assert %{status: :split, source: "tags"} =
             Collaborations.split_of(artist("Metallica & DJ Spooky").id)

    # Both parts are artists on MusicBrainz, the whole isn't.
    korn = Collaborations.split_of(artist("Korn & The Dust Brothers").id)
    assert %{status: :split, source: "musicbrainz"} = korn
    assert Enum.map(korn.split_members, & &1.member.name) == ["Korn", "The Dust Brothers"]
    # A real artist with "&" in their name.
    assert %{status: :whole} = Collaborations.split_of(artist("Simon & Garfunkel").id)
    # Only one part is known: left for an Editor, with what was found.
    assert %{status: :unsure, parts: ["Nobody", "Somebody"]} =
             Collaborations.split_of(artist("Nobody & Somebody").id)

    # The list shows the artists in a split, not the credit.
    names = listed()
    assert "Korn" in names and "The Dust Brothers" in names and "DJ Spooky" in names
    refute "Korn & The Dust Brothers" in names
    assert "Simon & Garfunkel" in names
    assert "Nobody & Somebody" in names

    # Each artist in it appears on the compilation.
    {:ok, %{appears_on: [%Release{title: "Spawn The Album"}]}} =
      Catalogue.get_artist(editor, artist("Korn").id)

    # Deciding again leaves what's decided alone.
    :ok = Collaborations.decide_all()
  end

  test "an Editor splits by hand, and makes it one artist again", %{editor: editor} do
    nobody = artist("Nobody & Somebody")
    :ok = Collaborations.split(editor, nobody.id, ["Nobody", "Somebody", " "])
    assert %{status: :split, source: "user"} = Collaborations.split_of(nobody.id)
    assert "Somebody" in listed()

    :ok = Collaborations.unsplit(editor, nobody.id)
    assert %{status: :whole} = Collaborations.split_of(nobody.id)
    assert "Nobody & Somebody" in listed()

    # Decided by hand, it isn't asked about again.
    :ok = Collaborations.decide_all()
    assert %{status: :whole, source: "user"} = Collaborations.split_of(nobody.id)

    assert {:error, :too_few} = Collaborations.split(editor, nobody.id, ["Nobody"])

    assert {:error, :unauthorized} =
             Collaborations.split(scope_fixture(:viewer), nobody.id, ["A", "B"])
  end

  test "an artist in a split stays while its credit does" do
    :ok = Collaborations.decide_all()
    Catalogue.remove_orphans!()
    assert artist("The Dust Brothers")
  end
end
