defmodule Cantella.BoxSetsTest do
  # Scans and Oban's queues are app-wide.
  use CantellaWeb.ConnCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Phoenix.LiveViewTest

  alias Cantella.{BoxSets, Catalogue, Library, Renaming, Repo}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  @box "Pink Floyd/Collections/Oh By The Way (511 2672)"

  setup %{tmp_dir: dir, conn: conn} do
    admin = scope_fixture(:admin)

    track!(dir, "#{@box}/Meddle (511 2672)/01 Echoes.flac", "Meddle", "Echoes", "511 2672", 1)
    track!(dir, "#{@box}/Animals (511 2672)/01 Dogs.flac", "Animals", "Dogs", "511 2672", 2)
    # A copy of Animals on its own, and another album beside the box.
    track!(dir, "Pink Floyd/Albums/Animals (CDP 1)/01 Dogs.flac", "Animals", "Dogs", "CDP 1", 3)
    track!(dir, "Pink Floyd/Collections/Echoes (X 1)/01 One.flac", "Echoes", "One", "X 1", 4)

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})
    scan(admin, root)

    %{
      admin: admin,
      editor: scope_fixture(:editor),
      root: root,
      dir: dir,
      conn: log_in_user(conn, admin.user)
    }
  end

  defp track!(dir, path, album, title, catalog, seconds) do
    audio_file!(Path.join(dir, path),
      tags: %{
        artist: "Pink Floyd",
        album_artist: "Pink Floyd",
        album: album,
        title: title,
        track: "1",
        CATALOGNUMBER: catalog
      },
      seconds: seconds / 10
    )
  end

  defp scan(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    for queue <- [:scans, :inspect, :catalogue], do: Oban.drain_queue(queue: queue)
  end

  defp release(title, catalog),
    do: Repo.get_by!(Release, title: title, catalog_number: catalog)

  defp confirm(editor) do
    {:ok, box} = BoxSets.confirm(editor, @box)
    box
  end

  test "a folder of albums sharing a catalogue number is suggested, nothing else", %{
    editor: editor
  } do
    assert [%{folder: @box, name: "Oh By The Way", catalog_number: "511 2672", releases: two}] =
             BoxSets.suggestions()

    assert Enum.map(two, & &1.title) == ["Animals", "Meddle"]
    assert Repo.all(Release) |> Enum.all?(&is_nil(&1.box_set_id))

    :ok = BoxSets.dismiss(editor, @box)
    assert BoxSets.suggestions() == []
  end

  test "disc folders with a numbered folder inside are still one album folder" do
    assert BoxSets.album_folder("A/Box/Phase/CD1/1/01.flac") == "A/Box/Phase"
    assert BoxSets.album_folder("A/Box/Phase/Disc 2/01.flac") == "A/Box/Phase"
    assert BoxSets.album_folder("A/Box/1999/01.flac") == "A/Box/1999"
  end

  test "a matched box offers its titles to the discs with the same timings", %{
    admin: admin,
    editor: editor,
    root: root,
    dir: dir
  } do
    for {disc, lengths} <- [{"CD1", [5, 9]}, {"CD2", [14, 20]}],
        {seconds, n} <- Enum.with_index(lengths, 1) do
      audio_file!(Path.join(dir, "Guide/Phase #{disc}/#{disc}/1/0#{n} Track #{n}.flac"),
        tags: %{
          album: "Phase #{disc}",
          album_artist: "Adams",
          title: "Track #{n}",
          track: "#{n}"
        },
        seconds: seconds
      )
    end

    scan(admin, root)
    releases = Enum.map(["Phase CD1", "Phase CD2"], &Repo.get_by!(Release, title: &1))
    {:ok, box} = BoxSets.create(editor, "Guide", Enum.map(releases, & &1.id))

    listed =
      for {disc, titles} <- [{5, [{"One", 5}, {"Two", 9}]}, {6, [{"Three", 14}, {"Four", 20}]}],
          {{title, seconds}, n} <- Enum.with_index(titles, 1) do
        %{"disc" => disc, "number" => n, "title" => title, "duration_ms" => seconds * 1000}
      end

    box
    |> Ecto.Changeset.change(
      source: "musicbrainz",
      external_id: Ecto.UUID.generate(),
      facts: %{"tracks" => listed}
    )
    |> Repo.update!()

    [_, second] = releases
    changes = Cantella.Suggestions.tracks_for_release(Repo.reload!(second))

    assert [{:gap, "Three"}, {:gap, "Four"}] =
             for(
               %{changes: list} <- changes,
               c <- list,
               c.field == :title,
               do: {c.kind, c.theirs}
             )
  end

  test "Viewers can't make or remove a box", %{editor: editor} do
    viewer = scope_fixture(:viewer)
    assert {:error, :unauthorized} = BoxSets.confirm(viewer, @box)
    assert {:error, :unauthorized} = BoxSets.remove(viewer, confirm(editor))
  end

  test "a confirmed box holds its folder's albums; the own copy stays outside", %{editor: editor} do
    box = confirm(editor)

    assert release("Meddle", "511 2672").box_set_id == box.id
    assert release("Animals", "511 2672").box_set_id == box.id
    refute release("Animals", "CDP 1").box_set_id
    assert BoxSets.suggestions() == []
    assert Catalogue.held_on_its_own?(release("Animals", "CDP 1").release_group_id)
    refute Catalogue.held_on_its_own?(release("Meddle", "511 2672").release_group_id)

    :ok = BoxSets.remove(editor, box)
    refute release("Meddle", "511 2672").box_set_id
    assert BoxSets.suggestions() == []
  end

  test "an album added to the folder later joins the box", %{
    admin: admin,
    editor: editor,
    root: root,
    dir: dir
  } do
    box = confirm(editor)
    # Tagged with another number: the folder still decides.
    track!(dir, "#{@box}/The Wall (511 2672)/01 Mother.flac", "The Wall", "Mother", "OTHER", 5)
    scan(admin, root)

    assert Repo.get_by!(Release, title: "The Wall").box_set_id == box.id
  end

  test "renaming keeps a boxed album inside the box's folder", %{editor: editor} do
    confirm(editor)

    meddle = release("Meddle", "511 2672")

    # Its own release has its own number: the album's folder carries that,
    # the box's folder carries the box's.
    Repo.insert!(%Cantella.ExternalLink{
      subject_type: "release",
      subject_id: meddle.id,
      source: "musicbrainz",
      external_id: "meddle-own-release",
      name: "Meddle",
      status: :linked,
      origin: :tags,
      details: %{"facts" => %{"catalog_number" => "SHVL 795"}}
    })

    {:ok, release} = Catalogue.get_release(editor, meddle.id)

    {:ok, plan} =
      Renaming.plan(editor, release,
        pattern: "%albumartist%/Albums/%album% (%catalognumber%)/$num(%tracknumber%,2). %title%"
      )

    assert [%{to: to}] = plan.files
    assert to == "#{@box}/Meddle (SHVL 795)/01. Echoes.flac"
  end

  test "a box can be made by hand", %{editor: editor} do
    ids = [release("Echoes", "X 1").id, release("Animals", "CDP 1").id]

    assert {:error, "Give the box a name."} = BoxSets.create(editor, " ", ids)
    assert {:error, "Choose two or more" <> _} = BoxSets.create(editor, "Mine", [hd(ids)])
    assert {:ok, box} = BoxSets.create(editor, "Mine", ids)
    assert box.folder =~ "/Mine"
    assert release("Echoes", "X 1").box_set_id == box.id
  end

  test "the pages: suggest, confirm, then one entry that opens", %{conn: conn} do
    meddle = release("Meddle", "511 2672")
    artist = meddle.artist_id

    {:ok, page, _} = live(conn, ~p"/artists/#{artist}")
    assert has_element?(page, "#box-suggestion-0", "Is Oh By The Way a box set?")

    # Saying yes goes on to the box, to match it and name it in the tags.
    {:ok, made, html} =
      page
      |> element("#box-suggestion-0 button", "Yes")
      |> render_click()
      |> follow_redirect(conn)

    assert html =~ "Oh By The Way is now a box set."
    assert has_element?(made, "#box-tags", "Name the box in the files")

    {:ok, page, _} = live(conn, ~p"/artists/#{artist}")
    refute has_element?(page, "#box-suggestion-0")
    assert has_element?(page, "#artist-box-sets", "Oh By The Way")
    assert has_element?(page, "#artist-box-sets", "Meddle")
    refute has_element?(page, "#artist-releases", "Meddle")
    assert has_element?(page, "#artist-releases", "Animals")

    {:ok, albums, _} = live(conn, ~p"/releases")
    refute has_element?(albums, "#releases", "Meddle")
    assert has_element?(albums, "#albums-box-sets", "Oh By The Way")

    {:ok, found, _} = live(conn, ~p"/releases?q=meddle")
    assert has_element?(found, "#albums-box-sets", "Oh By The Way")

    {:ok, boxed, _} = live(conn, ~p"/releases/#{meddle.id}")
    assert has_element?(boxed, "#release-in-box", "don't have it on its own")

    {:ok, own, _} = live(conn, ~p"/releases/#{release("Animals", "CDP 1").id}")
    assert has_element?(own, "[id^=release-also-boxed]", "Oh By The Way")

    box = Repo.one!(Cantella.BoxSets.BoxSet)
    {:ok, one, _} = live(conn, ~p"/box-sets/#{box.id}")
    assert has_element?(one, "#box-albums", "Meddle")
    assert has_element?(one, ~s(a[href="/artists/#{artist}"]), "Pink Floyd")

    {:ok, _, html} =
      one |> element("#box-remove") |> render_click() |> follow_redirect(conn, ~p"/box-sets")

    assert html =~ "No box sets yet."
  end
end
