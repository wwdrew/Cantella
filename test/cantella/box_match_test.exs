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

  use Oban.Testing, repo: Cantella.Repo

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

  test "a matched box's albums show its release date, and their own year as the original",
       %{conn: conn, editor: editor, box: box} do
    Repo.update_all(from(r in Release, where: r.title == "Meddle"), set: [year: 1971])
    :ok = BoxSets.link(editor, box, "https://www.discogs.com/release/999")

    {:ok, page, _} = live(conn, ~p"/box-sets/#{box.id}")
    html = page |> element("#box-albums") |> render()
    assert html =~ "2007-12-10"
    assert html =~ "orig. 1971"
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

  test "the box is written into the tags once approved", %{editor: editor, box: box, conn: conn} do
    {:ok, view, _} = live(conn, ~p"/box-sets/#{box.id}")

    view |> element("#box-preview-tags") |> render_click()
    assert has_element?(view, "#tag-preview", "3 files will change")
    assert has_element?(view, "#tag-preview", "Oh By The Way")
    # Looking writes nothing.
    refute_enqueued(worker: Cantella.Tagging.TagWriteWorker)

    view |> element("#write-tags") |> render_click()
    Oban.drain_queue(queue: :tags)

    for release <- box.releases,
        file <- files(release.id) do
      values = Cantella.Tagging.tag_values(file)
      assert values.grouping == "Oh By The Way"
      # An album's number isn't the box's, and none is confirmed yet: the file
      # keeps what it has.
      assert values.catalog_number == "511 2672"
      assert values.album == release.title
    end

    assert {:error, :unchanged} = BoxSets.tag_plan(editor, box)
    assert has_element?(view, "#box-tags", "Nothing to write")
  end

  test "each album's own number is confirmed on the page, then written to its files",
       %{editor: editor, box: box, conn: conn} do
    {:ok, view, _} = live(conn, ~p"/box-sets/#{box.id}")
    assert has_element?(view, "#box-numbers-check", "To check")

    [meddle, animals] = Enum.sort_by(box.releases, & &1.title) |> Enum.reverse()
    assert meddle.title == "Meddle"

    view
    |> form("#box-numbers-form", %{
      "numbers" => %{meddle.id => "SHVL 795", animals.id => ""}
    })
    |> render_submit()

    refute has_element?(view, "#box-numbers-check")
    assert {:ok, "SHVL 795"} = BoxSets.Numbers.confirmed(meddle.id)
    assert {:ok, nil} = BoxSets.Numbers.confirmed(animals.id)

    # Nothing was written by confirming.
    for file <- files(meddle.id),
        do: assert(Cantella.Tagging.tag_values(file).catalog_number == "511 2672")

    view |> element("#box-preview-tags") |> render_click()
    view |> element("#write-tags") |> render_click()
    Oban.drain_queue(queue: :tags)

    for file <- files(meddle.id) do
      values = Cantella.Tagging.tag_values(file)
      assert values.catalog_number == "SHVL 795"
      assert values.grouping == "Oh By The Way"
    end

    # An album with no number of its own keeps the file as it is.
    for file <- files(animals.id),
        do: assert(Cantella.Tagging.tag_values(file).catalog_number == "511 2672")

    view |> element("#box-numbers-forget") |> render_click()
    assert has_element?(view, "#box-numbers-check")
    assert BoxSets.Numbers.confirmed(meddle.id) == :unconfirmed
    assert {:error, :unauthorized} = BoxSets.Numbers.confirm(scope_fixture(:viewer), box, %{})
    assert editor
  end

  defp files(release_id) do
    Repo.all(
      from f in Cantella.Library.AudioFile,
        join: t in assoc(f, :track),
        where: t.release_id == ^release_id
    )
  end
end
