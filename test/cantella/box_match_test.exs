defmodule Cantella.BoxMatchTest do
  # Tokens and contacts are app-wide config.
  use CantellaWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures
  import Phoenix.LiveViewTest

  alias Cantella.{BoxSets, Issues, Library, Repo}
  alias Cantella.Catalogue.{MissingTracks, Release}

  @moduletag :tmp_dir

  @box "Pink Floyd/Collections/Oh By The Way (511 2672)"

  setup %{tmp_dir: dir, conn: conn} do
    connect_discogs()

    stub_discogs(fn
      %{request_path: "/releases/999"} = conn ->
        Req.Test.json(conn, %{
          "id" => 999,
          "title" => "Oh By The Way",
          "released" => "2007-12-10",
          "labels" => [%{"name" => "EMI", "catno" => "511 2672"}],
          "tracklist" =>
            for {position, title} <- [
                  {"1-1", "One Of These Days"},
                  {"1-2", "Echoes"},
                  {"2-1", "Dogs"},
                  {"2-2", "Sheep"},
                  {"3-1", "Time"},
                  {"3-2", "Money"}
                ] do
              %{"position" => position, "title" => title, "type_" => "track"}
            end
        })

      conn ->
        Cantella.DiscogsFixtures.answer(conn)
    end)

    admin = scope_fixture(:admin)

    track!(dir, "Meddle", "One Of These Days", 1, 1)
    track!(dir, "Meddle", "Echoes", 2, 2)
    track!(dir, "Animals", "Dogs", 1, 3)

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})
    {:ok, _} = Library.start_scan(admin, root)
    for queue <- [:scans, :inspect, :catalogue], do: Oban.drain_queue(queue: queue)

    editor = scope_fixture(:editor)
    {:ok, box} = BoxSets.confirm(editor, @box)
    {:ok, box} = BoxSets.get(editor, box.id)

    %{admin: admin, editor: editor, box: box, conn: log_in_user(conn, admin.user)}
  end

  defp track!(dir, album, title, number, seconds) do
    audio_file!(Path.join(dir, "#{@box}/#{album} (511 2672)/0#{number}.flac"),
      tags: %{
        artist: "Pink Floyd",
        album_artist: "Pink Floyd",
        album: album,
        title: title,
        track: "#{number}",
        CATALOGNUMBER: "511 2672"
      },
      seconds: seconds / 10
    )
  end

  defp id(title), do: Repo.get_by!(Release, title: title).id

  test "matched once, it's checked as a whole", %{editor: editor, box: box} do
    assert {:error, "Paste a" <> _} = BoxSets.link(editor, box, "https://example.com/1")
    assert :ok = BoxSets.link(editor, box, "https://www.discogs.com/release/999-Oh-By-The-Way")

    {:ok, box} = BoxSets.get(editor, box.id)
    animals = id("Animals")

    assert [%{title: "Sheep", release_id: ^animals}, %{release_id: nil, title: whole}] =
             BoxSets.missing(box)

    assert whole =~ "All 2 tracks of disc 3 (Time, Money"

    assert [%{title: "Sheep"}] = MissingTracks.for_release(animals)
    assert MissingTracks.for_release(id("Meddle")) == []

    {:ok, entries} = Issues.by_release(editor, [animals, id("Meddle")])
    kinds = Enum.flat_map(entries, fn e -> Enum.map(e.problems, & &1.kind) end)
    refute :unlinked in kinds
    assert :missing_tracks in kinds

    :ok = BoxSets.unlink(editor, box)
    assert MissingTracks.for_release(animals) == []
  end

  test "its albums are offered the box's catalogue number and date", %{editor: editor, box: box} do
    :ok = BoxSets.link(editor, box, "https://www.discogs.com/release/999")
    release = Repo.get!(Release, id("Meddle"))

    fields =
      editor
      |> Cantella.Catalogue.get_release(release.id)
      |> elem(1)
      |> Cantella.Suggestions.for_release()
      |> inspect()

    assert fields =~ "2007-12-10"
    assert fields =~ "EMI"
    refute fields =~ "Oh By The Way"
  end

  test "Viewers can't match it", %{box: box} do
    assert {:error, :unauthorized} =
             BoxSets.link(scope_fixture(:viewer), box, "https://www.discogs.com/release/999")
  end

  test "matching on its page shows what's missing", %{conn: conn, box: box} do
    {:ok, page, _} = live(conn, ~p"/box-sets/#{box.id}")

    page
    |> form("#box-link", url: "https://www.discogs.com/release/999")
    |> render_submit()

    assert has_element?(page, "#box-match", "Oh By The Way on Discogs")
    assert has_element?(page, "#box-missing", "Animals: Sheep")
  end

  test "discs of one album in a box are one album, whatever their IDs", %{
    admin: admin,
    editor: editor,
    tmp_dir: dir
  } do
    for {disc, mbid} <- [{1, nil}, {2, "5ae125b6-660c-3610-8d02-215cdca09430"}] do
      audio_file!(Path.join(dir, "#{@box}/Ummagumma (511 2672)/#{disc}-01.flac"),
        tags:
          %{
            artist: "Pink Floyd",
            album_artist: "Pink Floyd",
            album: "Ummagumma",
            title: "Part #{disc}",
            track: "1",
            disc: "#{disc}",
            CATALOGNUMBER: "511 2672"
          }
          |> then(&if(mbid, do: Map.put(&1, :MUSICBRAINZ_ALBUMID, mbid), else: &1)),
        seconds: disc / 7
      )
    end

    [root] = Repo.all(Cantella.Library.StorageRoot)
    {:ok, _} = Library.start_scan(admin, root)
    for queue <- [:scans, :inspect, :catalogue], do: Oban.drain_queue(queue: queue)

    assert [ummagumma] = Repo.all(from r in Release, where: r.title == "Ummagumma")
    assert ummagumma.box_set_id
    {:ok, release} = Cantella.Catalogue.get_release(editor, ummagumma.id)
    assert length(release.tracks) == 2
  end
end
