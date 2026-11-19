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
end
