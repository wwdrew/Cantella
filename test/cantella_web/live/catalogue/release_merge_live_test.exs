defmodule CantellaWeb.Catalogue.ReleaseMergeLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.Repo

  setup :log_in_editor

  test "a release offers to merge with a same-titled one of the same artist", %{conn: conn} do
    artist = Repo.insert!(%Artist{name: "Basement Jaxx", name_key: "basement jaxx"})

    big =
      Repo.insert!(%Release{
        title: "Remedy",
        artist_id: artist.id,
        musicbrainz_id: Ecto.UUID.generate(),
        grouping_key: "mb:big"
      })

    small =
      Repo.insert!(%Release{
        title: "Remedy",
        artist_id: artist.id,
        musicbrainz_id: Ecto.UUID.generate(),
        grouping_key: "mb:small"
      })

    {:ok, view, _html} = live(conn, ~p"/releases/#{small.id}")
    assert has_element?(view, "#merge-candidate-#{big.id}", "Remedy")

    # With no files to retag, there is nothing to merge yet.
    view |> element("#merge-candidate-#{big.id} button", "Merge them") |> render_click()
    assert render(view) =~ "Their files already agree"
    refute has_element?(view, "#merge-preview")
  end

  test "a set split into four parts asks if it was split and offers to merge them all", %{
    conn: conn
  } do
    artist = Repo.insert!(%Artist{name: "Hans Zimmer", name_key: "hans zimmer"})

    parts =
      for n <- 1..4 do
        Repo.insert!(%Release{
          title: "A Thousand Names For Joy",
          artist_id: artist.id,
          musicbrainz_id: Ecto.UUID.generate(),
          grouping_key: "mb:part#{n}"
        })
      end

    {:ok, view, html} = live(conn, ~p"/releases/#{hd(parts).id}")

    assert html =~ "Has this album been split up?"
    assert has_element?(view, "#merge-all", "Merge all into one")

    # No files to retag, so there is nothing to merge yet, but it must not crash.
    view |> element("#merge-all") |> render_click()
    assert render(view) =~ "Their files already agree" or render(view) =~ "couldn't be merged"
  end

  describe "from the Albums page" do
    @describetag :tmp_dir

    test "select two split releases, preview, and merge them", %{conn: conn, tmp_dir: dir} do
      import Cantella.AudioFixtures
      admin = Cantella.AccountsFixtures.scope_fixture(:admin)

      {:ok, root} =
        Cantella.Library.create_storage_root(admin, %{
          name: "Music #{System.unique_integer([:positive])}",
          path: dir
        })

      big = "a9434806-f96e-4d8a-a947-86d2167c9113"
      small = "868dd794-b2c3-4802-b348-9f9a5bb049ff"

      for {n, mbid} <- [{1, big}, {2, big}, {3, small}] do
        audio_file!(Path.join([dir, "Remedy", "#{n}.flac"]),
          tags: %{
            "artist" => "Basement Jaxx",
            "album_artist" => "Basement Jaxx",
            "album" => "Remedy",
            "date" => "1999",
            "track" => to_string(n),
            "title" => "T#{n}",
            "MUSICBRAINZ_ALBUMID" => mbid
          },
          seconds: 0.1
        )
      end

      {:ok, _} = Cantella.Library.start_scan(admin, root)
      Oban.drain_queue(queue: :scans)
      Oban.drain_queue(queue: :inspect)
      Oban.drain_queue(queue: :catalogue)
      assert Repo.aggregate(Release, :count) == 2

      {:ok, view, _html} = live(conn, ~p"/releases")
      view |> element("#releases-select") |> render_click()

      # An album that holds both selects both; otherwise click each.
      for r <- Repo.all(Release),
          has_element?(view, ~s(#select-#{r.id}[aria-pressed="false"])) do
        view |> element("#select-#{r.id}") |> render_click()
      end

      view |> element("#releases-merge") |> render_click()
      assert has_element?(view, "#merge-preview", "1 file")
      view |> element("#merge-confirm") |> render_click()
      Oban.drain_queue(queue: :tags, with_recursion: true)

      assert Repo.aggregate(Release, :count) == 1
    end

    test "tick the editions on the album page and merge them", %{conn: conn, tmp_dir: dir} do
      import Cantella.AudioFixtures
      admin = Cantella.AccountsFixtures.scope_fixture(:admin)

      {:ok, root} =
        Cantella.Library.create_storage_root(admin, %{
          name: "Music #{System.unique_integer([:positive])}",
          path: dir
        })

      big = "a9434806-f96e-4d8a-a947-86d2167c9113"
      small = "868dd794-b2c3-4802-b348-9f9a5bb049ff"

      for {n, mbid} <- [{1, big}, {2, big}, {3, small}] do
        audio_file!(Path.join([dir, "Remedy", "#{n}.flac"]),
          tags: %{
            "artist" => "Basement Jaxx",
            "album_artist" => "Basement Jaxx",
            "album" => "Remedy",
            "date" => "1999",
            "track" => to_string(n),
            "title" => "T#{n}",
            "MUSICBRAINZ_ALBUMID" => mbid
          },
          seconds: 0.1
        )
      end

      {:ok, _} = Cantella.Library.start_scan(admin, root)
      Oban.drain_queue(queue: :scans)
      Oban.drain_queue(queue: :inspect)
      Oban.drain_queue(queue: :catalogue)

      [a, b] = Repo.all(Release)
      group = a.release_group_id
      assert group && group == b.release_group_id

      {:ok, view, _html} = live(conn, ~p"/albums/#{group}")
      assert has_element?(view, "#merge-ticked[disabled]")

      for r <- [a, b], do: view |> element("#tick-#{r.id}") |> render_click()
      view |> element("#merge-ticked") |> render_click()
      assert has_element?(view, "#merge-preview", "1 file")

      view |> element("#merge-confirm") |> render_click()
      assert render(view) =~ "the tags are being written"

      # The write itself is covered above; here the page hands it over.
      assert Repo.aggregate(Cantella.Tagging.TagChange, :count) == 1
    end
  end
end
