defmodule CantellaWeb.SuggestedValuesLiveTest do
  # The token is app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    shining = %{"artist" => "Shining", "album_artist" => "Shining"}

    for {folder, tags} <- [
          {"blackjazz-cd",
           Map.merge(shining, %{
             "album" => "Blackjazz",
             "date" => "2010",
             "DISCOGS" => "2131338",
             "RELEASECOUNTRY" => "SE"
           })},
          {"blackjazz-web",
           Map.merge(shining, %{
             "album" => "Blackjazz",
             "date" => "2024",
             "DISCOGS_RELEASE_ID" => "30010"
           })}
        ],
        n <- [1, 2] do
      audio_file!(Path.join([dir, folder, "#{n}.flac"]),
        tags: Map.merge(tags, %{"title" => "T#{n}", "track" => "#{n}"}),
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

    %{
      cd: Repo.get_by!(Release, title: "Blackjazz", year: 2010),
      web: Repo.get_by!(Release, title: "Blackjazz", year: 2024)
    }
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "writing shows how far it's got, on the Release page", %{conn: conn, cd: cd} do
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")

      assert_progress(page, "#suggested-form", "#next-steps #tag-change-status")
    end

    test "writing shows how far it's got, on the suggestions page", %{conn: conn, cd: cd} do
      {:ok, page, _html} = live(conn, ~p"/releases/suggestions")
      page |> element("[id^=suggestions-artist-][id$=-toggle]") |> render_click()

      assert_progress(page, "#suggested-#{cd.id}-form", "#writing-#{cd.id}")
    end

    test "a Release's gaps are ticked, previewed and written", %{conn: conn, cd: cd} do
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      assert has_element?(page, "#suggested-label[data-kind=gap]", "Indie Recordings")
      assert has_element?(page, "#suggested-label input[checked]")
      assert has_element?(page, "#suggested-country[data-kind=differs]", "Discogs")
      refute has_element?(page, "#suggested-country input[checked]")

      page |> form("#suggested-form", use: ["label", "discogs_master_id"]) |> render_submit()
      editor = page

      assert has_element?(editor, "#tag-preview", "Indie Recordings")
      assert has_element?(editor, "#tag-preview", "227594")
      editor |> element("#write-tags") |> render_click()
      Oban.drain_queue(queue: :tags)

      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      refute has_element?(page, "#suggested-label")
      assert has_element?(page, "#edition-label", "Indie Recordings")

      assert has_element?(
               page,
               ~s(#release-value-label[data-provenance="accepted"]),
               "Discogs · accepted by"
             )

      change = Repo.get_by!(Cantella.Tagging.TagChange, release_id: cd.id)
      assert change.details["accepted"]["label"] == ["discogs"]
    end

    test "the preview opens under what was ticked, without leaving the page", %{
      conn: conn,
      cd: cd
    } do
      {:ok, page, _html} = live(conn, ~p"/releases/suggestions")
      page |> element("[id^=suggestions-artist-][id$=-toggle]") |> render_click()

      item = "#suggested-#{cd.id}"
      page |> form("#{item}-form", use: ["country"]) |> render_submit()

      # Inside that Release's own box, not the top of the page or another one.
      assert has_element?(page, "#{item} #{item}-preview-panel #tag-preview", "NO")
      assert has_element?(page, "#{item} input[value=country][checked]")
      refute has_element?(page, "#{item} input[value=label][checked]")

      page |> element("#back-to-editor") |> render_click()
      refute has_element?(page, "#tag-preview")

      page |> form("#{item}-form", use: ["label"]) |> render_submit()
      page |> element("#write-tags") |> render_click()
      refute has_element?(page, "#tag-preview")
      assert render(page) =~ "Writing tags to"

      Oban.drain_queue(queue: :tags)
      assert Cantella.Repo.get_by!(Cantella.Tagging.TagChange, release_id: cd.id)
    end

    test "on a Release's page the preview stays on that page", %{conn: conn, cd: cd} do
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      page |> form("#suggested-form", use: ["label"]) |> render_submit()

      assert has_element?(page, "#suggested #suggested-preview-panel #tag-preview")
      refute has_element?(page, "#release-editor-panel")

      page |> element("#back-to-editor") |> render_click()
      refute has_element?(page, "#tag-preview")
      assert has_element?(page, "#suggested-form")
    end

    test "fields sources agree on — empty or differing — are filled from Metadata", %{
      conn: conn,
      cd: cd
    } do
      {:ok, metadata, _html} = live(conn, ~p"/metadata")

      assert has_element?(
               metadata,
               "#attention-fill-empty",
               "Fill where sources agree"
             )

      {:ok, page, _html} =
        metadata
        |> element("#attention-fill-empty a")
        |> render_click()
        |> follow_redirect(conn, ~p"/metadata/fill")

      # Empty tags are ticked; ones that differ are apart and never are.
      assert has_element?(page, "#empty-label", "Indie Recordings")
      assert has_element?(page, "#empty-label input[checked]")
      assert has_element?(page, "#differs-country")
      refute has_element?(page, "#differs-form")

      page |> element("#differs-country button") |> render_click()
      # Files say SE; both sources say NO.
      assert has_element?(page, "#differs-form", "SE")
      refute has_element?(page, "#differs-form input[type=checkbox][checked]")

      page |> form("#fill-form", fields: ["label"]) |> render_submit()
      assert render(page) =~ "Writing tags to 2 albums."
      Oban.drain_queue(queue: :tags, with_recursion: true)

      change = Repo.get_by!(Cantella.Tagging.TagChange, release_id: cd.id)
      assert %{"label" => label_sources} = change.details["accepted"]
      assert "discogs" in label_sources
      refute change.details["accepted"]["country"]

      {:ok, after_fill, _html} = live(conn, ~p"/releases/#{cd.id}")
      assert has_element?(after_fill, "#edition-label", "Indie Recordings")
      assert has_element?(after_fill, "#edition-country", "SE")

      # The one that differs, ticked by hand.
      {:ok, page, _html} = live(conn, ~p"/metadata/fill")
      page |> element("#differs-country button") |> render_click()
      page |> form("#differs-form", releases: [cd.id]) |> render_change()
      page |> form("#differs-form", releases: [cd.id]) |> render_submit()
      Oban.drain_queue(queue: :tags, with_recursion: true)

      {:ok, after_differs, _html} = live(conn, ~p"/releases/#{cd.id}")
      assert has_element?(after_differs, "#edition-country", "NO")

      # A whole run is undone at once.
      {:ok, page, _html} = live(conn, ~p"/metadata/fill")
      [_differs_run, label_run] = Cantella.Suggestions.fill_runs()
      page |> element("#undo-#{label_run.batch}") |> render_click()
      Oban.drain_queue(queue: :tags, with_recursion: true)

      assert has_element?(page, "#run-#{label_run.batch}", "Undone")
      {:ok, after_undo, _html} = live(conn, ~p"/releases/#{cd.id}")
      refute has_element?(after_undo, "#edition-label", "Indie Recordings")
      assert has_element?(after_undo, "#edition-country", "NO")
    end

    test "a locked field is never suggested or filled", %{conn: conn, cd: cd} do
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      assert has_element?(page, "#suggested-label")

      page |> element("#release-value-label-lock") |> render_click()

      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      refute has_element?(page, "#suggested-label")

      {:ok, fill, _html} = live(conn, ~p"/metadata/fill")
      # Only the other copy still asks for a label.
      assert has_element?(fill, "#empty-label", "1 album")

      page |> element("#release-value-label-lock") |> render_click()
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      assert has_element?(page, "#suggested-label")
    end

    test "Keep mine, and grouping, from Needs attention", %{conn: conn, cd: cd, web: web} do
      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-suggested-values", "1 pair to group")

      {:ok, page, _html} =
        overview
        |> element("#attention-suggested-values a")
        |> render_click()
        |> follow_redirect(conn, ~p"/releases/suggestions")

      [a, b] = Enum.sort([cd.id, web.id])
      pair = "#grouping-suggestion-#{a}-#{b}"

      # The page starts with each artist folded.
      refute has_element?(page, pair)
      assert has_element?(page, "#suggestions-help", "Keep mine")
      page |> element("[id^=suggestions-artist-][id$=-toggle]") |> render_click()
      page |> element("#{pair} button", "Group them") |> render_click()
      refute has_element?(page, pair)

      page
      |> element("#suggested-#{cd.id}-country button", "Keep mine")
      |> render_click()

      refute has_element?(page, "#suggested-#{cd.id}-country")
      assert has_element?(page, "#suggested-#{cd.id}-label")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "sees no suggestions", %{conn: conn, cd: cd} do
      assert {:error, {:redirect, _}} = live(conn, ~p"/releases/suggestions")
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      refute has_element?(page, "#suggested")
    end
  end

  defp assert_progress(view, form, status) do
    view |> form(form, use: ["label"]) |> render_submit()
    view |> element("#write-tags") |> render_click()

    assert has_element?(view, ~s(#{status}[data-status="pending"]), "0 of 2 files")
    assert has_element?(view, "#{status} progress")
    refute has_element?(view, form)

    Oban.drain_queue(queue: :tags)
    assert has_element?(view, ~s(#{status}[data-status="completed"]), "2 files")
  end
end
