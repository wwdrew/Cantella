defmodule Cantella.Suggestions.VinylTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Catalogue, Library, Suggestions, Tagging}
  alias Cantella.Catalogue.Release
  alias Cantella.Suggestions.FromFiles

  @moduletag :tmp_dir

  defp file(path, comment \\ nil), do: %{path: path, fields: %{comment: comment}}

  describe "FromFiles.media/1" do
    test "files named by side and track, over three sides" do
      assert FromFiles.media([file("x/A01 One.flac"), file("x/B1 - Two.flac"), file("x/C1.flac")]) ==
               "Vinyl"
    end

    test "two sides could be a cassette" do
      assert FromFiles.media([file("x/A1 One.flac"), file("x/B1 Two.flac")]) == nil
    end

    test "every file says it's a vinyl rip" do
      assert FromFiles.media([file("x/01.flac", "2LP VinylRip")]) == "Vinyl"
      assert FromFiles.media([file("Album (Vinyl)/01.flac")]) == "Vinyl"
    end

    test "one vinyl bonus track says nothing of the album" do
      files = [file("x/01 One.mp3"), file("x/12 Violence (Vinyl Bonus Track).mp3")]
      assert FromFiles.media(files) == nil
      assert FromFiles.media([file("x/01.flac", "VinylRip"), file("x/02.flac")]) == nil
      assert FromFiles.media([file("Vinyl Confessions/01.flac")]) == nil
    end
  end

  describe "FromFiles.years/1" do
    defp dated(date), do: %{path: "x.flac", fields: %{date: date}}

    test "the earlier year is the original, the later this pressing's" do
      assert FromFiles.years([dated("2008 / 1994")]) == %{original_date: "1994", date: "2008"}
    end

    test "only two years, the same on every file" do
      assert FromFiles.years([dated("2008")]) == nil
      assert FromFiles.years([dated("2019/04")]) == nil
      assert FromFiles.years([dated("1994/2008"), dated("1994")]) == nil
      assert FromFiles.years([dated(nil)]) == nil
    end
  end

  test "precision counts the month and day, not a second year" do
    assert Enum.map(["1994", "1994-03", "1994-03-08", "1994/2008"], &FromFiles.precision/1) ==
             [1, 2, 3, 1]

    assert Enum.map(["2002 11 19", "2011-1107"], &FromFiles.precision/1) == [3, 3]
  end

  test "a date written another way is tidied, keeping its precision" do
    assert FromFiles.tidy_date([dated("2002 11 19")]) == "2002-11-19"
    assert FromFiles.tidy_date([dated("2011-1107")]) == "2011-11-07"
    assert FromFiles.tidy_date([dated("2002-11-19")]) == nil
    assert FromFiles.tidy_date([dated("1994/2008")]) == nil
  end

  test "suggests the tidy date for unlinked files", %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    audio_file!(Path.join(dir, "Band/1.flac"),
      tags: %{artist: "Band", album: "Record", title: "T", track: "1", date: "2002 11 19"}
    )

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    assert [%{field: :date, theirs: "2002-11-19"}] =
             Suggestions.for_release(Repo.get_by!(Release, title: "Record"))
  end

  test "splits a two-year date, and the album stays the same one", %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- 1..2 do
      audio_file!(Path.join(dir, "Band/#{n}.flac"),
        tags: %{artist: "Band", album: "Record", title: "T#{n}", track: "#{n}", date: "1994/2008"},
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    release = Repo.get_by!(Release, title: "Record")
    found = Map.new(Suggestions.for_release(release), &{&1.field, &1})
    assert %{kind: :differs, theirs: "2008", sources: ["files"]} = found.date
    assert %{kind: :gap, theirs: "1994", sources: ["files"]} = found.original_date
    assert [_] = Suggestions.waiting_all()

    {:ok, loaded} = Catalogue.get_release(admin, release.id)
    edits = Suggestions.edits(release, [:date, :original_date])
    {:ok, plan} = Tagging.plan(admin, loaded, %{release: edits, tracks: %{}})
    {:ok, _} = Tagging.create_change(admin, loaded, plan)
    Oban.drain_queue(queue: :tags)
    Oban.drain_queue(queue: :catalogue)

    assert [%{id: id, year: 2008}] = Repo.all(Release)
    assert id == release.id
    assert Suggestions.for_release(Repo.get!(Release, id)) == []
  end

  test "an unlinked rip is suggested Vinyl, from its files", %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for {name, n} <- Enum.with_index(["A01 One", "B01 Two", "C01 Three"], 1) do
      audio_file!(Path.join(dir, "Band/#{name}.flac"),
        tags: %{artist: "Band", album: "Record", title: name, track: "#{n}"},
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    release = Repo.get_by!(Release, title: "Record")

    assert [%{field: :media, kind: :gap, theirs: "Vinyl", sources: ["files"]}] =
             Suggestions.for_release(release)

    assert [%{release: %{title: "Record"}}] = Suggestions.waiting_all()
    assert Suggestions.edits(release, [:media]) == %{media: "Vinyl"}
    assert Suggestions.source_name("files") == "Your files"
  end
end
