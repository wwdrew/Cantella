defmodule SongOrbit.Tagging.ArtistEditTest do
  use SongOrbit.DataCase, async: true

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.Library
  alias SongOrbit.Catalogue.{Artist, Release}
  alias SongOrbit.Media.Mutagen
  alias SongOrbit.Tagging.ArtistEdit

  @moduletag :tmp_dir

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

    # A misspelt artist across an album, a live album with an album artist,
    # a compilation, and a joint credit.
    track.(
      "Blackjazz/01.flac",
      %{artist: "Shinning", album: "Blackjazz", title: "A", track: "1"},
      0.1
    )

    track.(
      "Blackjazz/02.flac",
      %{artist: "Shinning", album: "Blackjazz", title: "B", track: "2"},
      0.2
    )

    track.(
      "Blackjazz/03.flac",
      %{artist: "Shinning feat. Ihsahn", album: "Blackjazz", title: "C", track: "3"},
      0.3
    )

    track.(
      "Live/01.flac",
      %{
        artist: "Shinning",
        album_artist: "Shinning",
        album: "Live",
        genre: "Live",
        title: "D",
        track: "1"
      },
      0.4
    )

    track.(
      "Comp/01.flac",
      %{artist: "Shinning", album: "Comp", compilation: "1", title: "E", track: "1"},
      0.5
    )

    track.(
      "Comp/02.flac",
      %{artist: "Enslaved", album: "Comp", compilation: "1", title: "F", track: "2"},
      0.6
    )

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{root: root, editor: scope_fixture(:editor), artist: Repo.get_by!(Artist, name: "Shinning")}
  end

  defp tags(root, rel) do
    {:ok, %{tags: tags}} = Mutagen.read(Path.join(root.path, rel))
    Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)
  end

  defp rename!(editor, artist, name) do
    {:ok, plan} = ArtistEdit.plan(editor, artist, name)
    {:ok, change} = ArtistEdit.create(editor, artist, plan)
    Oban.drain_queue(queue: :tags)
    {plan, change}
  end

  test "renames the artist wherever it's credited, and nothing else", %{
    editor: editor,
    root: root,
    artist: artist
  } do
    {plan, change} = rename!(editor, artist, "Shining")

    assert change.summary == "Artist renamed: Shinning → Shining"

    assert plan.files |> Enum.map(& &1.file.relative_path) |> Enum.sort() ==
             ["Blackjazz/01.flac", "Blackjazz/02.flac", "Comp/01.flac", "Live/01.flac"]

    assert Enum.any?(plan.notices, &(&1 =~ "Shinning feat. Ihsahn"))

    assert %{"artist" => ["Shining"]} = tags(root, "Blackjazz/01.flac")

    assert %{"artist" => ["Shining"], "albumartist" => ["Shining"], "genre" => ["Live"]} =
             tags(root, "Live/01.flac")

    assert %{"artist" => ["Shinning feat. Ihsahn"]} = tags(root, "Blackjazz/03.flac")
    assert %{"artist" => ["Enslaved"]} = tags(root, "Comp/02.flac")

    # The same Artist, renamed in place; its Releases follow.
    assert %Artist{name: "Shining"} = Repo.reload!(artist)
    assert %Release{artist_id: id} = Repo.get_by!(Release, title: "Live")
    assert id == artist.id
    refute Repo.get_by(Artist, name: "Shinning")
  end

  test "renaming to an existing Artist's name joins the two", %{
    editor: editor,
    root: root,
    artist: artist
  } do
    # "Enslaved" already exists, from the compilation.
    enslaved = Repo.get_by!(Artist, name: "Enslaved")
    rename!(editor, artist, "Enslaved")

    assert %{"artist" => ["Enslaved"]} = tags(root, "Blackjazz/01.flac")
    refute Repo.get(Artist, artist.id)
    assert %Release{artist_id: id} = Repo.get_by!(Release, title: "Live")
    assert id == enslaved.id
  end

  test "the same name, or none, is nothing to do", %{editor: editor, artist: artist} do
    assert {:error, :unchanged} = ArtistEdit.plan(editor, artist, "Shinning")
    assert {:error, :unchanged} = ArtistEdit.plan(editor, artist, "  ")
  end

  test "only Editors may rename", %{artist: artist} do
    assert {:error, :unauthorized} = ArtistEdit.plan(scope_fixture(:viewer), artist, "Shining")
  end
end
