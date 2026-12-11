defmodule Cantella.FilesOutsideCatalogueTest do
  # Oban's queues are app-wide.
  use Cantella.DataCase, async: false

  import Cantella.AudioFixtures

  alias Cantella.{Issues, Library, Repo, Splitting}
  alias Cantella.Catalogue.Release
  alias Cantella.Library.{Attention, AudioFile}

  @moduletag :tmp_dir

  # As EAC writes it, catalogue number in the title.
  @cue """
  REM GENRE "Thrash Metal"
  REM DATE 1991
  PERFORMER "Overkill"
  TITLE "Horrorscope (AMCY-287)"
  FILE "Overkill - Horrorscope (AMCY-287).flac" WAVE
    TRACK 01 AUDIO
      TITLE "Coma"
      INDEX 01 00:00:00
    TRACK 02 AUDIO
      TITLE "Infectious"
      INDEX 01 00:01:00
  """

  defp ffmpeg, do: System.find_executable("ffmpeg") || "ffmpeg"

  # A disc image with no tags at all, as the real Horrorscope rip is.
  defp untagged_image!(path) do
    File.mkdir_p!(Path.dirname(path))

    {_, 0} =
      System.cmd(
        ffmpeg(),
        ~w(-v error -y -f lavfi -i sine=f=440:d=3:r=44100 -ac 2 -sample_fmt s16 -map_metadata -1 -flags +bitexact -fflags +bitexact) ++
          [path]
      )
  end

  setup %{tmp_dir: dir} do
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})
    %{admin: admin, root: root, dir: dir}
  end

  defp scan(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  defp file(rel), do: Repo.get_by!(AudioFile, relative_path: rel)

  describe "a disc image with no tags" do
    test "its cue sheet places it as an album, so it can be split", %{
      admin: admin,
      root: root,
      dir: dir
    } do
      folder = Path.join(dir, "1991 - Horrorscope (MMG Inc., AMCY-287, Japan)")
      untagged_image!(Path.join(folder, "Overkill - Horrorscope (AMCY-287).flac"))
      File.write!(Path.join(folder, "Overkill - Horrorscope (AMCY-287).cue"), @cue)
      scan(admin, root)

      assert %Release{} = release = Repo.one!(Release) |> Repo.preload(:artist)
      assert release.title == "Horrorscope"
      assert release.catalog_number == "AMCY-287"
      assert release.year == 1991
      assert release.artist.name == "Overkill"

      {:ok, release} = Cantella.Catalogue.get_release(admin, release.id)
      assert {:ok, %{cue: %{tracks: [_, _]}}} = Splitting.for_release(release)

      assert {:ok, [%{problems: problems}]} = Issues.by_release(admin, [release.id])
      assert Enum.any?(problems, &(&1.kind == :disc_image))

      # The file's own tags were never changed: the cue only placed it.
      refute Map.has_key?(
               file(
                 "1991 - Horrorscope (MMG Inc., AMCY-287, Japan)/Overkill - Horrorscope (AMCY-287).flac"
               ).tags,
               "album"
             )
    end

    test "without a cue sheet it's listed as in no album, with no tags at all", %{
      admin: admin,
      root: root,
      dir: dir
    } do
      untagged_image!(Path.join([dir, "Loose", "image.flac"]))
      scan(admin, root)

      assert Repo.aggregate(Release, :count) == 0

      assert {:ok, %{entries: [entry], total: 1}} =
               Attention.list_audio_files(admin, filter: :not_in_album)

      assert entry.relative_path == "Loose/image.flac"
      assert Attention.not_in_album_reason(entry) == "No tags at all"

      assert {:ok, %{not_in_album: 1, examples: %{not_in_album: [_]}}} = Attention.overview(admin)
    end
  end

  test "tagged files with no album tag are in no album, and say so", %{
    admin: admin,
    root: root,
    dir: dir
  } do
    audio_file!(Path.join([dir, "Singles", "1.flac"]),
      tags: %{"artist" => "PIG", "title" => "Painiac"},
      seconds: 0.2
    )

    scan(admin, root)

    assert {:ok, %{entries: [entry]}} = Attention.list_audio_files(admin, filter: :not_in_album)
    assert Attention.not_in_album_reason(entry) == "No album tag"
  end

  test "a cue sheet Cantella can't split says why, instead of nothing", %{
    admin: admin,
    root: root,
    dir: dir
  } do
    folder = Path.join(dir, "Two Files")

    audio_file!(Path.join(folder, "image.flac"),
      tags: %{"artist" => "A", "album" => "Two Files", "title" => "Image"},
      seconds: 0.5
    )

    File.write!(Path.join(folder, "image.cue"), """
    FILE "image.flac" WAVE
      TRACK 01 AUDIO
        INDEX 01 00:00:00
    FILE "other.flac" WAVE
      TRACK 02 AUDIO
        INDEX 01 00:00:00
    """)

    scan(admin, root)
    {:ok, release} = Cantella.Catalogue.get_release(admin, Repo.one!(Release).id)

    assert Splitting.for_release(release) ==
             {:error, "its cue sheet names 2 audio files, not one"}

    assert {:ok, [%{problems: problems}]} = Issues.by_release(admin, [release.id])
    assert Enum.any?(problems, &(&1.kind == :disc_image))
  end

  test "an unreadable file beside an album's tracks is a damaged file on that album", %{
    admin: admin,
    root: root,
    dir: dir
  } do
    folder = Path.join(dir, "Second Nature")

    for n <- 1..2 do
      audio_file!(Path.join(folder, "0#{n + 1} Track.flac"),
        tags: %{
          "artist" => "The Young Gods",
          "album" => "Second Nature",
          "title" => "T#{n}",
          "track" => "#{n + 1}"
        },
        seconds: 0.2
      )
    end

    # Its header is zeros, as the real one's is.
    File.write!(Path.join(folder, "01 Lucidogen.flac"), :binary.copy(<<0>>, 4096))
    scan(admin, root)

    release = Repo.one!(Release)
    assert [damaged] = Attention.damaged_beside(release.id)
    assert damaged.relative_path == "Second Nature/01 Lucidogen.flac"

    assert {:ok, [%{problems: problems}]} = Issues.by_release(admin, [release.id])
    assert %{kind: :damaged, count: 1} = Enum.find(problems, &(&1.kind == :damaged))

    # Unreadable files are their own list, not in "no album".
    assert {:ok, %{total: 0}} = Attention.list_audio_files(admin, filter: :not_in_album)
  end
end
