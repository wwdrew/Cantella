defmodule CantellaWeb.MetadataLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.Library

  @moduletag :tmp_dir

  test "with nothing waiting, says so", context do
    %{conn: conn} = log_in_viewer(context)
    {:ok, page, _html} = live(conn, ~p"/metadata")
    render_async(page)

    assert has_element?(page, "#nothing-to-review")
    refute has_element?(page, "#metadata-connections")
    assert has_element?(page, "#nav-metadata")
  end

  test "counts Releases that look uncatalogued", %{tmp_dir: dir} = context do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- [1, 2] do
      audio_file!(Path.join([dir, "Cowboys from Hell (Custom Remaster)", "#{n}.flac"]),
        tags: %{
          "album" => "Cowboys from Hell",
          "album_artist" => "Pantera",
          "title" => "T#{n}",
          "track" => "#{n}"
        },
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{conn: conn} = log_in_editor(context)
    {:ok, page, _html} = live(conn, ~p"/metadata")
    render_async(page)

    assert has_element?(
             page,
             "#review-from-sources #attention-uncatalogued-hints",
             "Cowboys from Hell"
           )

    refute has_element?(page, "#nothing-to-review")
    refute has_element?(page, "#review-your-tags")
  end

  describe "Completeness" do
    setup %{tmp_dir: dir} do
      admin = scope_fixture(:admin)

      {:ok, root} =
        Library.create_storage_root(admin, %{
          name: "Music #{System.unique_integer([:positive])}",
          path: dir
        })

      for {n, genre} <- [{1, "Metal"}, {2, "Groove Metal"}] do
        audio_file!(Path.join([dir, "Vulgar Display of Power", "#{n}.flac"]),
          tags: %{
            "album" => "Vulgar Display of Power",
            "album_artist" => "Pantera",
            "artist" => "Pantera",
            "genre" => genre,
            "date" => "1992",
            "title" => "T#{n}",
            "track" => "#{n}"
          },
          seconds: n / 10
        )
      end

      audio_file!(Path.join([dir, "Spawn", "1.flac"]),
        tags: %{"album" => "Spawn", "album_artist" => "Pantera", "artist" => "Pantera"},
        seconds: 0.3
      )

      {:ok, _} = Library.start_scan(admin, root)
      Oban.drain_queue(queue: :scans)
      Oban.drain_queue(queue: :inspect)
      Oban.drain_queue(queue: :catalogue)

      vulgar = Cantella.Repo.get_by!(Cantella.Catalogue.Release, title: "Vulgar Display of Power")
      spawn = Cantella.Repo.get_by!(Cantella.Catalogue.Release, title: "Spawn")
      %{admin: admin, vulgar: vulgar, spawn: spawn}
    end

    test "counts missing and mixed fields per Release", %{
      admin: admin,
      vulgar: vulgar,
      spawn: spawn
    } do
      {:ok, %{releases: 2, fields: fields}} = Cantella.Catalogue.Completeness.report(admin)
      by_field = Map.new(fields, &{&1.field, &1})

      assert by_field.genre.missing == MapSet.new([spawn.id])
      assert by_field.genre.mixed == MapSet.new([vulgar.id])
      assert by_field.date.missing == MapSet.new([spawn.id])
      assert MapSet.size(by_field.date.mixed) == 0
      assert by_field.title.missing == MapSet.new([spawn.id])
      assert by_field.title.mixed == nil
      assert by_field.musicbrainz.missing == MapSet.new([vulgar.id, spawn.id])

      Cantella.Catalogue.Uncatalogued.mark(admin, spawn.id, "own_recording")
      {:ok, %{fields: fields}} = Cantella.Catalogue.Completeness.report(admin)
      by_field = Map.new(fields, &{&1.field, &1})
      assert by_field.musicbrainz.missing == MapSet.new([vulgar.id])
      assert by_field.label.of == 1
      assert by_field.genre.of == 2
    end

    test "links each count to the Releases it covers",
         %{vulgar: vulgar, spawn: spawn} = context do
      %{conn: conn} = log_in_viewer(context)
      {:ok, page, _html} = live(conn, ~p"/metadata")
      render_async(page)

      assert has_element?(page, "#completeness-genre-missing", "1 missing")
      assert has_element?(page, "#completeness-genre", "50%")
      assert has_element?(page, "#completeness-genre-mixed", "1 mixed")
      assert has_element?(page, "#completeness-complete", "album artist")
      refute has_element?(page, "#completeness-album_artist")

      {:ok, releases, _html} =
        page
        |> element("#completeness-genre-mixed")
        |> render_click()
        |> follow_redirect(conn, ~p"/releases?mixed=genre")

      assert has_element?(releases, "h1", "Releases whose files differ on genre")
      assert has_element?(releases, "#filtered-releases", vulgar.title)
      refute has_element?(releases, "#filtered-releases", spawn.title)

      {:ok, releases, _html} = live(conn, ~p"/releases?missing=title")
      assert has_element?(releases, "h1", "Releases with Tracks missing a track title")
      assert has_element?(releases, "#filtered-releases", spawn.title)

      {:ok, releases, _html} = live(conn, ~p"/releases?missing=nonsense")
      assert has_element?(releases, "h1", "Albums")
      refute has_element?(releases, "#filtered-releases")
    end
  end
end
