defmodule Cantella.Catalogue.SharedReleaseIdTest do
  @moduledoc """
  A box set's albums can all carry the box's one MusicBrainz release ID.
  """
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Catalogue, Library}
  alias Cantella.Catalogue.{Release, Track}
  alias Cantella.Tagging.BulkFields

  @moduletag :tmp_dir

  @box "af6d5943-1b91-42bd-90bb-2b7468c5c51e"

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    %{admin: admin, root: root, dir: dir}
  end

  defp add!(dir, folder, album, tracks, extra \\ %{}) do
    for {number, title} <- tracks do
      audio_file!(Path.join([dir, folder, "#{extra["disc"] || 1}-#{number}.flac"]),
        tags:
          Map.merge(
            %{
              "artist" => "Pink Floyd",
              "album_artist" => "Pink Floyd",
              "album" => album,
              "date" => "2007",
              "track" => to_string(number),
              "title" => title,
              "MUSICBRAINZ_ALBUMID" => @box
            },
            extra
          ),
        seconds: 0.1
      )
    end
  end

  defp scan!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  # Each Release's title with its Tracks as {disc, number, title, files}.
  defp catalogue do
    for release <- Repo.all(from r in Release, order_by: r.title), into: %{} do
      tracks =
        Repo.all(from t in Track, where: t.release_id == ^release.id)
        |> Repo.preload(:audio_files)
        |> Enum.map(&{&1.disc_number, &1.track_number, &1.title, length(&1.audio_files)})
        |> Enum.sort()

      {release.title, tracks}
    end
  end

  # The Wall's folder sorts last and holds the most files.
  defp box!(dir) do
    add!(dir, "A Saucerful", "A Saucerful Of Secrets", [{1, "Let There Be"}, {2, "Remember"}])
    add!(dir, "Animals", "Animals", [{1, "Pigs on the Wing"}, {2, "Dogs"}])
    add!(dir, "The Wall", "The Wall", [{1, "In the Flesh?"}, {2, "Thin Ice"}, {3, "Mother"}])
  end

  @split %{
    "A Saucerful Of Secrets" => [{1, 1, "Let There Be", 1}, {1, 2, "Remember", 1}],
    "Animals" => [{1, 1, "Pigs on the Wing", 1}, {1, 2, "Dogs", 1}],
    "The Wall" => [{1, 1, "In the Flesh?", 1}, {1, 2, "Thin Ice", 1}, {1, 3, "Mother", 1}]
  }

  test "albums sharing a release ID and a track slot stay separate albums", context do
    %{admin: admin, root: root, dir: dir} = context
    box!(dir)
    scan!(admin, root)

    assert catalogue() == @split

    groups = Repo.all(from r in Release, select: r.release_group_id)
    assert length(Enum.uniq(groups)) == 3

    # A track found later joins its own album, though its slot is free elsewhere.
    add!(dir, "Animals", "Animals", [{3, "Sheep"}])
    scan!(admin, root)

    assert catalogue()["Animals"] ==
             [{1, 1, "Pigs on the Wing", 1}, {1, 2, "Dogs", 1}, {1, 3, "Sheep", 1}]

    assert length(catalogue()["The Wall"]) == 3
  end

  test "albums already mixed come apart, and the largest keeps the Release", context do
    %{admin: admin, root: root, dir: dir} = context
    add!(dir, "The Wall", "The Wall", [{1, "In the Flesh?"}, {2, "Thin Ice"}, {3, "Mother"}])
    scan!(admin, root)
    wall = Repo.one!(Release)

    add!(dir, "A Saucerful", "A Saucerful Of Secrets", [{1, "Let There Be"}, {2, "Remember"}])
    add!(dir, "Animals", "Animals", [{1, "Pigs on the Wing"}, {2, "Dogs"}])
    scan!(admin, root)

    assert catalogue() == @split
    assert Repo.get!(Release, wall.id).title == "The Wall"

    # Cataloguing the Release again changes nothing.
    Catalogue.recatalogue_release!(wall.id)
    assert catalogue() == @split
  end

  test "a split album keeps its Release when its title is edited", context do
    %{admin: admin, root: root, dir: dir} = context
    box!(dir)
    scan!(admin, root)
    animals = Repo.get_by!(Release, title: "Animals")

    editor = scope_fixture(:editor)
    subject = {:release, animals.id}
    {:ok, plan} = BulkFields.plan(editor, subject, :album, "Animals (Box Edition)")
    {:ok, _change} = BulkFields.create(editor, subject, plan)
    Oban.drain_queue(queue: :tags, with_recursion: true)

    assert Repo.get!(Release, animals.id).title == "Animals (Box Edition)"
    assert length(catalogue()["Animals (Box Edition)"]) == 2
    assert length(catalogue()["The Wall"]) == 3
  end

  test "discs with their own names under one release ID stay one Release", context do
    %{admin: admin, root: root, dir: dir} = context
    add!(dir, "Set/CD1", "Demanufacture", [{1, "Demanufacture"}], %{"disc" => "1"})
    add!(dir, "Set/CD2", "Remanufacture", [{1, "Remanufacture"}], %{"disc" => "2"})
    scan!(admin, root)

    assert [{_title, [{1, 1, _, 1}, {2, 1, _, 1}]}] = Map.to_list(catalogue())
  end

  test "copies of a track whose album is spelt differently stay together", context do
    %{admin: admin, root: root, dir: dir} = context
    add!(dir, "flac", "Animals", [{2, "Dogs"}])
    add!(dir, "other", "Animals (Remastered)", [{2, "Dogs"}])
    scan!(admin, root)

    assert [{_title, [{1, 2, "Dogs", 2}]}] = Map.to_list(catalogue())
  end
end
