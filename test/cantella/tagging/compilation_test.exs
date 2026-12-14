defmodule Cantella.Tagging.CompilationTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Catalogue, Library, Repo}
  import Ecto.Query
  alias Cantella.Catalogue.Release
  alias Cantella.Media.Mutagen
  alias Cantella.Tagging.Compilation

  @moduletag :tmp_dir

  @artists ["Kingmaker", "Thunder", "Blue Pearl"]

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    track = fn rel, tags, seconds ->
      audio_file!(Path.join(dir, rel), tags: tags, seconds: seconds)
    end

    for {artist, n} <- Enum.with_index(@artists, 1) do
      track.(
        "Various Artists/Gimme Shelter/0#{n}.flac",
        %{
          artist: artist,
          album_artist: artist,
          album: "Gimme Shelter",
          title: "Gimme Shelter",
          date: "1993",
          track: "#{n}"
        },
        n / 10
      )
    end

    # Three artists' own albums of one name, loose in one folder.
    for {artist, n} <- Enum.with_index(["Queen", "ABBA", "Blur"], 4) do
      track.(
        "Loose/#{artist}.flac",
        %{artist: artist, album_artist: artist, album: "Hits", title: artist, track: "1"},
        n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{root: root, editor: scope_fixture(:editor)}
  end

  defp releases(title), do: Repo.all(from r in Release, where: r.title == ^title)

  test "writes Various Artists to every file, and they become one album", %{
    editor: editor,
    root: root
  } do
    assert [first, _, _] = releases("Gimme Shelter")
    assert {:ok, found} = Compilation.plan(editor, first.id)
    assert Enum.map(found.tracks, & &1.artist) == @artists
    assert length(found.plan.files) == 3

    assert {:ok, change} = Compilation.create(editor, first.id, found)
    assert change.kind == :move
    Oban.drain_queue(queue: :tags)
    Oban.drain_queue(queue: :catalogue)

    assert [album] = releases("Gimme Shelter")
    assert {:ok, album} = Catalogue.get_release(editor, album.id)
    assert album.artist.name == "Various Artists"
    assert album.compilation
    assert length(album.tracks) == 3

    {:ok, %{tags: tags}} =
      Mutagen.read(Path.join(root.path, "Various Artists/Gimme Shelter/02.flac"))

    tags = Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)
    assert tags["albumartist"] == ["Various Artists"]
    assert tags["artist"] == ["Thunder"]
    assert Compilation.detect(album.id) == nil
  end

  test "leaves albums whose track numbers clash alone" do
    assert [first, _, _] = releases("Hits")
    assert Compilation.detect(first.id) == nil
  end

  test "only Editors can plan it" do
    [first | _] = releases("Gimme Shelter")
    assert {:error, :unauthorized} = Compilation.plan(scope_fixture(:viewer), first.id)
  end

  describe "on a release page" do
    setup :log_in_editor

    test "offers to make it one album, and does", %{conn: conn} do
      [first, _, _] = releases("Gimme Shelter")
      {:ok, page, _} = live(conn, ~p"/releases/#{first.id}")
      render_async(page)

      key = "#release-issues-#{first.id}"
      assert has_element?(page, "#{key}-compilation-toggle", "One compilation?")
      assert has_element?(page, "#{key}-compilation-tracks li", "Thunder")

      page |> element("#{key}-compilation-go") |> render_click()
      Oban.drain_queue(queue: :tags)
      Oban.drain_queue(queue: :catalogue)

      assert [_one] = releases("Gimme Shelter")
    end
  end
end
