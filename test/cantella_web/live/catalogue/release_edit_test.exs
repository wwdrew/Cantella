defmodule CantellaWeb.Catalogue.ReleaseEditTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  import Ecto.Query

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.{Release, Track}
  alias Cantella.Media.Mutagen

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- 1..2 do
      tags = %{artist: "Shining", album: "Blackjazz", date: "2010", title: "T#{n}", track: "#{n}"}
      audio_file!(Path.join(dir, "Blackjazz/0#{n}.flac"), tags: tags, seconds: n / 10)
    end

    audio_file!(Path.join(dir, "phone/Blackjazz/01.m4a"),
      tags: %{
        artist: "Shining",
        album: "Blackjazz",
        date: "2010",
        title: "T1 (phone)",
        track: "1"
      },
      seconds: 0.1
    )

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    %{root: root, release: Repo.one!(Release)}
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "edits, previews and writes a Release, and the page follows live", %{
      conn: conn,
      root: root,
      release: release,
      user: user
    } do
      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")
      assert has_element?(page, "#edit-tags")
      assert has_element?(page, "#release-tab-metadata")
      assert has_element?(page, ~s(#release-value-date[data-provenance="tags"]), "2010")

      track =
        Repo.one!(
          from t in Track, where: t.release_id == ^release.id, order_by: t.track_number, limit: 1
        )

      assert has_element?(
               page,
               ~s(#edit-track-tags-#{track.id}[href="/releases/#{release.id}?panel=edit&track=#{track.id}"])
             )

      page |> element("#release-tab-metadata") |> render_click()
      assert has_element?(page, "#edit-tags-metadata")

      # Opens in place, under the header: no new screen.
      view = page
      view |> element("#edit-tags-metadata") |> render_click()
      assert_patch(view, ~p"/releases/#{release.id}?panel=edit")

      # The phone Copy's title differs: Mixed, best Copy first.
      assert has_element?(view, "#release-editor .mixed", "T1 (phone)")

      view
      |> form("#release-editor",
        release: %{album_artist: "Shining", genre: "Jazz Metal, Avant-garde"}
      )
      |> render_submit()

      assert has_element?(view, "#tag-preview", "3 files will change")
      assert has_element?(view, "#tag-preview", "Shining")
      assert has_element?(view, "#preview-notices", "M4A holds one genre")

      view |> element("#write-tags") |> render_click()
      assert_patch(view, ~p"/releases/#{release.id}")
      refute has_element?(view, "#release-editor")

      assert has_element?(page, ~s(#tag-change-status[data-status="pending"]))
      Oban.drain_queue(queue: :tags)

      assert has_element?(page, ~s(#tag-change-status[data-status="completed"]), "3 files")
      assert has_element?(page, "#release-artist", "Shining")

      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")

      assert has_element?(
               page,
               ~s(#release-value-genre[data-provenance="edited"]),
               "Edited by #{user.username}"
             )

      assert has_element?(page, ~s(#release-value-genre a[title="Was empty"]))
      assert has_element?(page, ~s(#release-value-date[data-provenance="tags"]))

      file = Repo.get_by!(Cantella.Library.AudioFile, relative_path: "Blackjazz/02.flac")
      {:ok, file_page, _html} = live(conn, ~p"/library/files/#{file.id}")
      assert has_element?(file_page, ~s(#file-value-title[data-provenance="tags"]), "T2")

      {:ok, %{tags: tags}} = Mutagen.read(Path.join(root.path, "Blackjazz/02.flac"))
      assert tags["ALBUMARTIST"] == ["Shining"]
      assert tags["GENRE"] == ["Jazz Metal", "Avant-garde"]
    end

    test "only changed fields are written; resolving a Mixed field writes it everywhere", %{
      conn: conn,
      release: release
    } do
      {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}?panel=edit")

      view |> form("#release-editor") |> render_submit()
      assert has_element?(view, "#tag-preview", "Nothing to change")
      view |> element("#back-to-editor") |> render_click()

      [track_one | _] = Repo.preload(release, :tracks).tracks |> Enum.sort_by(& &1.track_number)
      view |> element(~s(#edit-track-#{track_one.id} .mixed button)) |> render_click()
      view |> form("#release-editor") |> render_submit()

      assert has_element?(view, "#tag-preview", "1 file will change")
      assert has_element?(view, "#tag-preview", "T1 (phone)")
    end
  end

  describe "Locks" do
    setup :log_in_editor

    test "a locked field is read-only in the editor and left out of edits", %{
      conn: conn,
      release: release
    } do
      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")
      page |> element("#release-value-date-lock") |> render_click()
      assert has_element?(page, ~s(#release-value-date[data-locked="true"]))

      {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}?panel=edit")
      assert has_element?(view, "#release-date[readonly]")
      assert has_element?(view, "#unlock-date", "Unlock to edit")

      # Even if a locked value is sent, the plan leaves it out.
      view
      |> form("#release-editor", release: %{date: "1999", album_artist: "Shining"})
      |> render_submit()

      assert has_element?(view, "#tag-preview", "Shining")
      refute has_element?(view, "#tag-preview", "1999")

      view |> element("#back-to-editor") |> render_click()
      view |> element("#unlock-date") |> render_click()
      refute has_element?(view, "#release-date[readonly]")

      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")
      page |> element("#lock-all") |> render_click()
      assert has_element?(page, "#release-locked")
      page |> element("#unlock-all") |> render_click()
      refute has_element?(page, "#release-locked")
    end

    test "a locked field changed outside Cantella is kept or put back", %{
      conn: conn,
      root: root,
      release: release
    } do
      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")
      page |> element("#release-value-date-lock") |> render_click()

      # Another tool changes every file's date, under whatever key its format uses.
      outside = fn date ->
        for file <- Repo.all(Cantella.Library.AudioFile) do
          tags =
            Map.new(file.tags, fn {key, values} ->
              if String.downcase(key) in ["date", "©day"], do: {key, [date]}, else: {key, values}
            end)

          file |> Ecto.Changeset.change(tags: tags) |> Repo.update!()
        end
      end

      outside.("2011")

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-locked-changed", "Blackjazz")

      {:ok, metadata, _html} = live(conn, ~p"/metadata")
      assert has_element?(metadata, "#review-your-tags #attention-locked-changed")

      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")
      assert has_element?(page, "#release-value-date-changed", "Locked as “2010”")
      page |> element("#release-value-date-keep") |> render_click()
      refute has_element?(page, "#release-value-date-changed")
      assert has_element?(page, ~s(#release-value-date[data-locked="true"]))

      outside.("2012")
      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")
      assert has_element?(page, "#release-value-date-changed", "Locked as “2011”")

      view = page
      view |> element("#release-value-date-put-back") |> render_click()

      assert has_element?(view, "#tag-preview", "2011")
      view |> element("#write-tags") |> render_click()
      Oban.drain_queue(queue: :tags)

      {:ok, %{tags: tags}} = Mutagen.read(Path.join(root.path, "Blackjazz/02.flac"))
      assert tags["DATE"] == ["2011"]
      assert %{count: 0} = Cantella.Tagging.Locks.attention()
    end
  end

  describe "Undo and Revert" do
    setup :log_in_editor

    defp write_edit!(view) do
      view |> form("#release-editor", release: %{album_artist: "Shining (NO)"}) |> render_submit()
      view |> element("#write-tags") |> render_click()
      Oban.drain_queue(queue: :tags)
    end

    test "the change banner's Undo previews and writes the reversal", %{
      conn: conn,
      root: root,
      release: release
    } do
      {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}?panel=edit")
      write_edit!(view)

      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")

      # Opens in place on the Release page.
      page |> element("#undo-change") |> render_click()
      revert = page
      assert has_element?(revert, "#revert-summary", "Undo: Blackjazz: album artist")
      assert has_element?(revert, "#tag-preview", "3 files will change")

      revert |> element("#write-tags") |> render_click()
      refute has_element?(revert, "#revert-panel")
      Oban.drain_queue(queue: :tags)

      {:ok, %{tags: tags}} = Mutagen.read(Path.join(root.path, "Blackjazz/01.flac"))
      refute Map.has_key?(tags, "ALBUMARTIST")
    end

    test "the Revert page lists the history and goes back to how it was found", %{
      conn: conn,
      root: root,
      release: release
    } do
      path = Path.join(root.path, "Blackjazz/02.flac")
      original = File.read!(path)

      {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}?panel=edit")
      write_edit!(view)

      {:ok, revert, _html} = live(conn, ~p"/releases/#{release.id}?panel=revert")
      assert has_element?(revert, "#tag-history", "Blackjazz: album artist")

      revert |> element("#back-to-found") |> render_click()
      assert has_element?(revert, "#tag-preview", "Goes back exactly to its Tag Snapshot")
      revert |> element("#write-tags") |> render_click()
      Oban.drain_queue(queue: :tags)

      assert File.read!(path) == original
    end
  end

  describe "Unwritten Tag Changes" do
    setup :log_in_editor

    setup %{root: root} do
      dirs = ["", "Blackjazz", "phone", "phone/Blackjazz"]
      for dir <- dirs, do: File.chmod!(Path.join(root.path, dir), 0o555)
      on_exit(fn -> for dir <- dirs, do: File.chmod(Path.join(root.path, dir), 0o755) end)
      %{dirs: dirs}
    end

    test "are listed on the release page and in Needs attention, and written on request", %{
      conn: conn,
      root: root,
      release: release,
      dirs: dirs
    } do
      {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}?panel=edit")
      view |> form("#release-editor", release: %{album_artist: "Shining"}) |> render_submit()
      assert has_element?(view, "#preview-unwritable", "Its Storage Root is read-only")

      # Nothing is writable, but the edit can still be kept.
      assert has_element?(view, "#write-tags", "Keep the edit")
      view |> element("#write-tags") |> render_click()
      Oban.drain_queue(queue: :tags)

      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")
      assert has_element?(page, "#unwritten-changes", "3 tag changes aren't in their files yet")
      assert has_element?(page, "#unwritten-changes", "Its Storage Root is read-only")
      assert has_element?(page, "#release-artist", "Shining")
      refute has_element?(page, "#unwritten-changes-write-ready")

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-unwritten", "3")

      for dir <- dirs, do: File.chmod!(Path.join(root.path, dir), 0o755)
      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")
      assert has_element?(page, "#unwritten-changes", "Ready to write")

      page |> element("#unwritten-changes-write-ready") |> render_click()
      Oban.drain_queue(queue: :tags)
      refute has_element?(page, "#unwritten-changes")

      {:ok, %{tags: tags}} = Mutagen.read(Path.join(root.path, "Blackjazz/01.flac"))
      assert tags["ALBUMARTIST"] == ["Shining"]
    end
  end

  test "Viewers can't edit", %{conn: conn, release: release} do
    %{conn: conn} = log_in_viewer(%{conn: conn})
    {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")
    refute has_element?(page, "#edit-tags")
    {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}?panel=edit")
    refute has_element?(page, "#release-editor")
    assert {:error, {:redirect, _}} = live(conn, ~p"/releases/#{release.id}/edit")
    assert {:error, {:redirect, _}} = live(conn, ~p"/releases/#{release.id}/revert")
    refute has_element?(page, "#revert-tags")
  end
end
