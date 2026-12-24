defmodule CantellaWeb.OverviewLiveTest do
  # Writes settings or Storage Roots other tests also write: run alone, or the
  # unique indexes deadlock.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Cantella.{Library, Repo}
  alias Cantella.Library.{AudioFile, Scan, StorageRoot}

  defp insert_file!(root, rel, attrs) do
    Repo.insert!(
      struct!(
        %AudioFile{
          storage_root_id: root.id,
          relative_path: rel,
          format: :flac,
          size: 31_457_280,
          duration_ms: 225_000,
          mtime: DateTime.utc_now(:second),
          last_seen_at: DateTime.utc_now()
        },
        attrs
      )
    )
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "says there's nothing to see in an empty library", %{conn: conn, user: user} do
      {:ok, view, html} = live(conn, ~p"/")
      render_async(view, 5_000)
      assert html =~ user.username
      assert has_element?(view, "#stat-tracks", "0")
      assert has_element?(view, "#needs-attention", "Nothing needs your attention")
      assert has_element?(view, "#library-activity", "No Storage Roots yet")
      refute has_element?(view, "#library-activity a", "Add one")
    end

    test "shows the library before it has checked what needs attention", %{conn: conn} do
      html = conn |> get(~p"/") |> html_response(200)
      page = LazyHTML.from_document(html)

      assert Enum.count(LazyHTML.query(page, "#stat-tracks")) == 1
      assert Enum.count(LazyHTML.query(page, "#needs-you-checking")) == 1
      assert Enum.empty?(LazyHTML.query(page, "#needs-attention"))
    end

    test "has no health score before there are Releases", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      assert has_element?(view, "#widget-health #health-none")
    end

    test "scores the library's health and links to what to fix", %{conn: conn} do
      Repo.insert!(%Cantella.Catalogue.Release{title: "Spawn", grouping_key: "spawn"})

      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      assert has_element?(view, "#health-score")
      assert has_element?(view, "#widget-health #health-tags a", "1")
      refute has_element?(view, "#health-all-good")

      {:ok, _list, html} =
        view
        |> element("#widget-health #health-tags a")
        |> render_click()
        |> follow_redirect(conn)

      assert html =~ "Releases with incomplete tags"
    end

    test "says what to do about files in the wrong library", %{conn: conn} do
      root =
        Repo.insert!(%StorageRoot{
          name: "Masters #{System.unique_integer([:positive])}",
          path: "/music/#{System.unique_integer([:positive])}",
          holds: "lossless"
        })

      insert_file!(root, "Low/02 Breaking Glass.mp3", %{format: :mp3, codec: "mp3"})

      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      assert has_element?(view, "#attention-misplaced", "Settings → Storage Roots")
      assert has_element?(view, "#attention-misplaced", "No Storage Root holds lossy")

      lossy =
        Repo.insert!(%StorageRoot{
          name: "Lossy #{System.unique_integer([:positive])}",
          path: "/music/#{System.unique_integer([:positive])}",
          holds: "lossy"
        })

      assert lossy.holds == "lossy"
      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      assert has_element?(view, "#attention-misplaced", "Settings → Storage Roots")
      refute has_element?(view, "#attention-misplaced", "No Storage Root holds")
    end

    test "shows what's in the library and what needs attention", %{conn: conn} do
      root =
        Repo.insert!(%StorageRoot{
          name: "NAS #{System.unique_integer([:positive])}",
          path: "/music/#{System.unique_integer([:positive])}"
        })

      insert_file!(root, "Low/01 Speed of Life.flac", %{
        tags: %{"TITLE" => ["Speed of Life"], "ARTIST" => ["David Bowie"]},
        pictures: [%{"type" => "Front cover"}]
      })

      unreadable =
        insert_file!(root, "Low/02 Breaking Glass.mp3", %{
          format: :mp3,
          inspection_error: "Bad",
          snapshot_error: "Not a FLAC, MP3, MP4 or Ogg file"
        })

      gone = insert_file!(root, "Low/03 Gone.flac", %{missing_since: DateTime.utc_now(:second)})

      Repo.insert!(%Scan{
        storage_root_id: root.id,
        status: :completed,
        started_at: DateTime.utc_now(),
        finished_at: DateTime.utc_now(:second),
        files_seen: 2,
        problems_found: 4
      })

      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      assert has_element?(view, "#count-files", "2")
      assert has_element?(view, "#health-audio-files", "files in 1 Storage Root")
      assert has_element?(view, "#needs-you", "7")
      assert has_element?(view, "#health-playing-time", "8 min")
      assert has_element?(view, "#stat-storage", "60.0 MB")
      assert has_element?(view, "#needs-attention", "7 items")

      assert has_element?(
               view,
               ~s(#attention-no-snapshot a[href="/library/files?filter=no_snapshot"])
             )

      assert has_element?(view, ~s(#attention-missing a[href="/library/files?filter=missing"]))
      assert has_element?(view, "#attention-unreadable", "1")

      assert has_element?(
               view,
               ~s(#attention-unreadable a[href="/library/files/#{unreadable.id}"]),
               "Low/02 Breaking Glass.mp3"
             )

      assert has_element?(view, ~s(#attention-missing a[href="/library/files/#{gone.id}"]))
      refute has_element?(view, "#attention-missing", "more")
      assert has_element?(view, "#attention-scan-problems", "4")
      refute has_element?(view, "#attention-scan-problems a[href]")

      # Graded: what is wrong comes first, then the details that differ.
      assert has_element?(view, "#attention-level-wrong", "Wrong")
      assert has_element?(view, "#attention-level-differs", "Differs")
      assert has_element?(view, ~s(#attention-missing[data-level="wrong"]))
      assert has_element?(view, ~s(#attention-no-snapshot[data-level="differs"]))
      assert has_element?(view, "#attention-split", "wrong")

      assert has_element?(
               view,
               ~s(#latest-scan-#{root.id}[data-status="completed"][title*="2 Audio Files"])
             )

      assert has_element?(view, "#stat-artwork", "1 of 2")
      # One FLAC and one MP3 are present; the missing FLAC isn't counted.
      assert has_element?(view, "#family-lossless", "1")
      assert has_element?(view, "#family-lossy", "1")
      refute has_element?(view, "#family-hires")
    end

    test "lists the first few files of each problem, then how many more", %{conn: conn} do
      root =
        Repo.insert!(%StorageRoot{
          name: "NAS #{System.unique_integer([:positive])}",
          path: "/music/#{System.unique_integer([:positive])}"
        })

      for n <- 1..5 do
        insert_file!(root, "Spawn/0#{n}.m4a", %{missing_since: DateTime.utc_now(:second)})
      end

      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      assert has_element?(view, "#attention-missing", "Spawn/01.m4a")
      assert has_element?(view, "#attention-missing", "Spawn/03.m4a")
      refute has_element?(view, "#attention-missing", "Spawn/04.m4a")
      assert has_element?(view, "#attention-missing", "and 2 more")
    end

    test "shows every section in the sidebar, none disabled", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)
      assert has_element?(view, ~s(#nav-overview[aria-current="page"]))
      assert has_element?(view, "#nav-discover")
      refute has_element?(view, ~s(#sidebar [aria-disabled="true"]))
      assert has_element?(view, "#nav-releases")
      refute has_element?(view, "#nav-storage-roots")
    end
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "says what to do first, quickest jobs ahead of the rest", %{conn: conn} do
      release = Repo.insert!(%Cantella.Catalogue.Release{title: "Spawn", grouping_key: "spawn"})

      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)
      refute has_element?(view, "#start-here")

      Repo.insert!(%Cantella.ExternalLink{
        subject_type: "release",
        subject_id: release.id,
        source: "musicbrainz",
        external_id: Ecto.UUID.generate(),
        name: "Spawn",
        status: :conflict,
        origin: :tags
      })

      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      assert has_element?(view, "#start-here", "MusicBrainz link conflicts (1)")
      assert has_element?(view, ~s(#start-here-open[href="/releases/conflicts/musicbrainz"]))
    end
  end

  describe "as an Admin" do
    setup :log_in_admin

    @tag :tmp_dir
    test "updates live when a Scan changes", %{conn: conn, scope: scope, tmp_dir: dir} do
      {:ok, root} =
        Library.create_storage_root(scope, %{
          name: "Music #{System.unique_integer([:positive])}",
          path: dir
        })

      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)
      assert has_element?(view, "#latest-scan-#{root.id}", "Never scanned")

      {:ok, _scan} = Library.start_scan(scope, root)
      assert has_element?(view, ~s(#latest-scan-#{root.id}[data-status="queued"]))
    end

    test "a burst of changes reloads once, and once more after a cool-down", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      send(view.pid, {:discogs, :changed})
      send(view.pid, {:discogs, :changed})

      assert %{cooling?: true, dirty?: true} = :sys.get_state(view.pid).socket.assigns
    end
  end
end
