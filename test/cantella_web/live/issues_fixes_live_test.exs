defmodule CantellaWeb.IssuesFixesLiveTest do
  # Discogs and MusicBrainz are configured app-wide.
  use CantellaWeb.ConnCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Phoenix.LiveViewTest
  import Ecto.Query
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.{ExternalLink, Library, Repo}
  alias Cantella.Catalogue.Release
  alias Cantella.Editions.{Candidate, Search}
  alias Cantella.Media.Mutagen
  alias Cantella.Tagging.FieldLock

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    connect_musicbrainz()
    stub_musicbrainz()

    for n <- [1, 2] do
      audio_file!(Path.join([dir, "Shining", "Blackjazz", "0#{n} T#{n}.flac"]),
        tags: %{
          artist: "Shining",
          album_artist: "Shining",
          album: "Blackjazz",
          date: "2010",
          genre: "Jazz",
          title: "T#{n}",
          track: n,
          disc: 1
        },
        seconds: 0.1 * n
      )
    end

    admin = Cantella.AccountsFixtures.scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Shelf", path: dir})
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    release = Repo.get_by!(Release, title: "Blackjazz")

    # Discogs: linked to 222 (with its tracklist and Master), the tags say 111.
    link = fn attrs ->
      Repo.insert!(
        struct(
          ExternalLink,
          Map.merge(
            %{subject_type: "release", subject_id: release.id, source: "discogs", origin: :tags},
            attrs
          )
        )
      )
    end

    link.(%{
      external_id: "222",
      name: "Blackjazz (CD)",
      status: :linked,
      details: %{
        "master_id" => "9",
        "facts" => %{"tracks" => [%{"disc" => 1, "number" => 1, "composer" => "Munkeby"}]}
      }
    })

    conflict = link.(%{external_id: "111", name: "Blackjazz (LP)", status: :conflict})

    # Another edition under the same Master, in a Release Group of its own.
    other = Repo.insert!(%Release{title: "Blackjazz", year: 2024, grouping_key: "other-bj"})

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: other.id,
      source: "discogs",
      external_id: "333",
      status: :linked,
      origin: :tags,
      details: %{"master_id" => "9"}
    })

    # MusicBrainz: not linked, one candidate waiting.
    search =
      Repo.insert!(%Search{
        release_id: release.id,
        source: "musicbrainz",
        searched_at: DateTime.utc_now(:second),
        outcome: :waiting
      })

    Repo.insert!(%Candidate{
      search_id: search.id,
      external_id: "aaaaaaaa-0000-4000-8000-00000000000b",
      title: "Blackjazz",
      year: 2010,
      country: "NO",
      formats: ["CD"],
      position: 0
    })

    # Locked as Metal; the files now say Jazz.
    lock = Repo.insert!(%FieldLock{release_id: release.id, field: "genre", value: "Metal"})

    # A rip log with a problem.
    Repo.insert!(%Cantella.RipLogs.Log{
      release_id: release.id,
      path: Path.join([dir, "Shining", "Blackjazz", "Blackjazz.log"]),
      ripper: "EAC",
      signature: :unsigned,
      problems: ["Not ripped in secure mode"]
    })

    %{release: release, other: other, conflict: conflict, lock: lock, search: search}
  end

  defp open_line(conn, release, kind) do
    {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}?tab=issues")
    render_async(view)
    line = "#release-issues-#{release.id}-#{kind}"
    view |> element("#{line}-toggle") |> render_click()
    {view, "#{line}-body", "#release-issues-#{release.id}"}
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "a link the tags disagree with is settled in its line", %{
      conn: conn,
      release: release,
      conflict: conflict
    } do
      {view, body, card} = open_line(conn, release, :link_conflicts)
      assert has_element?(view, body, "your tags say")
      assert has_element?(view, ~s(#{body} a[href="https://www.discogs.com/release/111"]))

      view |> element("#{card}-discogs-use") |> render_click()
      assert Repo.reload!(conflict).status == :linked
    end

    test "the Stages: the files come first, and tag fixes wait for them", %{
      conn: conn,
      release: release
    } do
      {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}?tab=issues")
      render_async(view)
      strip = "#release-issues-#{release.id}-stages"

      assert has_element?(view, "#{strip}-shape[data-state=now]", "Files")
      assert has_element?(view, "#{strip}-tags[data-state=waits]", "waits for files")

      assert has_element?(
               view,
               "#release-issues-#{release.id}-link_conflicts-waits",
               "waits for files first"
             )

      assert has_element?(view, "#next-step-1", "Sort out the files first")
      refute has_element?(view, "#next-step-2")
    end

    test "one source linked is enough: no edition to link (ADR-0015)", %{
      conn: conn,
      release: release
    } do
      {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}?tab=issues")
      render_async(view)
      refute has_element?(view, "#release-issues-#{release.id}-unlinked")
    end

    test "an edition to link: candidates shown, and None of these settles it", %{
      conn: conn,
      release: release,
      search: search
    } do
      # With no source linked at all, it's an issue.
      Repo.update_all(
        from(l in ExternalLink,
          where: l.subject_id == ^release.id and l.subject_type == "release"
        ),
        set: [status: :rejected]
      )

      {view, body, card} = open_line(conn, release, :unlinked)
      assert has_element?(view, body, "MusicBrainz")
      assert has_element?(view, body, "2010 · NO · CD")
      assert has_element?(view, "#{body} button", "This is mine")

      view |> element("#{card}-musicbrainz-none") |> render_click()
      assert Repo.reload!(search).dismissed_at
    end

    test "same album? is answered in its line", %{conn: conn, release: release, other: other} do
      {view, body, card} = open_line(conn, release, :grouping)
      assert has_element?(view, body, "Discogs say it's the same album")

      view |> element("#{card}-same-#{other.id}") |> render_click()

      assert Repo.reload!(release).release_group_id ==
               Repo.reload!(other).release_group_id
    end

    test "a changed lock: keep the files' value", %{conn: conn, release: release, lock: lock} do
      {view, body, card} = open_line(conn, release, :locked_changed)
      assert has_element?(view, body, "locked as Metal, the files now say Jazz")

      view |> element("#{card}-lock-keep-#{lock.id}") |> render_click()
      assert Repo.reload!(lock).value == "Jazz"
    end

    test "a changed lock: put the locked value back, previewed then written", %{
      conn: conn,
      release: release,
      lock: lock,
      tmp_dir: dir
    } do
      {view, body, card} = open_line(conn, release, :locked_changed)

      view |> element("#{card}-lock-preview-#{lock.id}") |> render_click()
      assert has_element?(view, body, "2 files will change")

      view |> element("#{card}-lock-write-#{lock.id}") |> render_click()
      Oban.drain_queue(queue: :tags)

      {:ok, %{tags: tags}} = Mutagen.read(Path.join([dir, "Shining", "Blackjazz", "01 T1.flac"]))
      assert Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)["genre"] == ["Metal"]
    end

    test "rip problems: shown, and the logs read again from the line", %{
      conn: conn,
      release: release
    } do
      {view, body, card} = open_line(conn, release, :rips)
      assert has_element?(view, body, "Blackjazz.log")
      assert has_element?(view, body, "Not ripped in secure mode")

      view |> element("#{card}-rips-read") |> render_click()
      assert_enqueued(worker: Cantella.RipLogs.Worker, args: %{"release_id" => release.id})
    end

    test "the sources' track tags: previewed, then written", %{
      conn: conn,
      release: release,
      tmp_dir: dir
    } do
      {view, body, card} = open_line(conn, release, :track_tags)
      assert has_element?(view, body, "1 empty track tag to fill")
      assert has_element?(view, body, "1. T1 · composer")

      view |> element("#{card}-tracks-gaps") |> render_click()
      assert has_element?(view, body, "1 file will change")

      view |> element("#{card}-tracks-write") |> render_click()
      Oban.drain_queue(queue: :tags)

      {:ok, %{tags: tags}} = Mutagen.read(Path.join([dir, "Shining", "Blackjazz", "01 T1.flac"]))
      assert Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)["composer"] == ["Munkeby"]
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "sees the problems but not the fixes", %{conn: conn, release: release} do
      {view, body, _card} = open_line(conn, release, :link_conflicts)
      assert has_element?(view, body, "Only Editors can fix this.")
    end
  end
end
