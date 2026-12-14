defmodule Cantella.Suggestions.VinylTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Library, Suggestions}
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
