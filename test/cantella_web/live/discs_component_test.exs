defmodule CantellaWeb.Catalogue.DiscsComponentTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Ecto.Query

  alias Cantella.{Catalogue, Library, Repo}
  alias Cantella.Catalogue.Release
  alias Cantella.Media.Mutagen

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Discs #{System.unique_integer([:positive])}",
        path: dir
      })

    for disc <- [9, 10], n <- 1..2 do
      audio_file!(Path.join(dir, "Quandary/#{disc}-0#{n}.flac"),
        tags: %{
          album: "Quandary",
          album_artist: "Douglas Adams",
          artist: "Douglas Adams",
          title: "T#{disc}#{n}",
          date: "2018-09-20",
          track: "#{n}",
          disc: "#{disc}"
        },
        seconds: n / 10 + disc
      )
    end

    audio_file!(Path.join(dir, "Box/01.flac"),
      tags: %{
        album: "The Box",
        album_artist: "Douglas Adams",
        artist: "Douglas Adams",
        title: "B1",
        date: "2018-09-20",
        track: "1",
        disc: "1"
      },
      seconds: 0.9
    )

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    [%{id: id}] = Repo.all(from r in Release, where: r.title == "Quandary")
    %{release_id: id, dir: dir}
  end

  test "renumbers discs and writes the new numbers", %{conn: conn, release_id: id, dir: dir} do
    conn = log_in_user(conn, user_fixture(:editor))
    {:ok, view, _} = live(conn, ~p"/releases/#{id}?panel=discs")

    assert has_element?(view, "#renumber-disc-9[value='9']")
    assert has_element?(view, "#renumber-disc-10[value='10']")

    view
    |> form("#discs-form", %{"discs" => %{"9" => "12", "10" => "13"}})
    |> render_submit()

    assert has_element?(view, "#tag-preview")
    view |> element("#write-tags") |> render_click()
    Oban.drain_queue(queue: :tags)

    assert {:ok, %{tags: tags}} = Mutagen.read(Path.join(dir, "Quandary/9-01.flac"))
    assert inspect(tags) =~ "12"

    {:ok, release} = Catalogue.get_release(scope_fixture(:editor), id)
    assert release.tracks |> Enum.map(& &1.disc_number) |> Enum.uniq() |> Enum.sort() == [12, 13]
  end

  test "moving a two-disc album into a bigger one asks for each disc", %{
    conn: conn,
    release_id: id
  } do
    conn = log_in_user(conn, user_fixture(:editor))
    [%{id: box}] = Repo.all(from r in Release, where: r.title == "The Box")
    {:ok, view, _} = live(conn, ~p"/releases/#{id}?panel=move")

    view |> form("#move-form", move: %{to: box}) |> render_change()
    assert has_element?(view, "#move-disc-9")
    assert has_element?(view, "#move-disc-10")
    refute has_element?(view, "#move-disc")

    ids = Repo.all(from t in Cantella.Catalogue.Track, where: t.release_id == ^id, select: t.id)

    view
    |> form("#move-form", move: %{to: box, tracks: ids, discs: %{"9" => "12", "10" => "13"}})
    |> render_submit()

    assert has_element?(view, "#tag-preview")
    assert has_element?(view, "#tag-preview", "13")
  end

  test "two discs can't share a number", %{conn: conn, release_id: id} do
    conn = log_in_user(conn, user_fixture(:editor))
    {:ok, view, _} = live(conn, ~p"/releases/#{id}?panel=discs")

    view |> form("#discs-form", %{"discs" => %{"9" => "12", "10" => "12"}}) |> render_submit()
    assert render(view) =~ "same number"
    refute has_element?(view, "#tag-preview")
  end
end
