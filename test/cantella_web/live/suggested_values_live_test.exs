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

    test "a Release's gaps are ticked, previewed and written", %{conn: conn, cd: cd} do
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      assert has_element?(page, "#suggested-label[data-kind=gap]", "Indie Recordings")
      assert has_element?(page, "#suggested-label input[checked]")
      assert has_element?(page, "#suggested-country[data-kind=differs]", "Discogs says")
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

      label = "#{cd.id}:label"
      country = "#{cd.id}:country"
      assert has_element?(page, "#fill-#{cd.id}", "Indie Recordings")
      assert has_element?(page, ~s(#fill-#{cd.id} input[value="#{label}"][checked]))
      # Files say SE; both sources say NO — offered as a differ.
      assert has_element?(page, ~s(#fill-#{cd.id} input[value="#{country}"][checked]))
      assert has_element?(page, "#fill-#{cd.id}", "SE →")

      page |> form("#fill-form", chosen: [label, country]) |> render_change()
      assert has_element?(page, "#fill-write", "Write to 1 release")

      {:ok, _metadata, html} =
        page
        |> form("#fill-form", chosen: [label, country])
        |> render_submit()
        |> follow_redirect(conn, ~p"/metadata")

      assert html =~ "Writing tags to 1 Release."
      Oban.drain_queue(queue: :tags)

      change = Repo.get_by!(Cantella.Tagging.TagChange, release_id: cd.id)

      assert %{"label" => label_sources, "country" => country_sources} =
               change.details["accepted"]

      assert "discogs" in label_sources
      assert "discogs" in country_sources

      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      assert has_element?(page, "#edition-label", "Indie Recordings")
      assert has_element?(page, "#edition-country", "NO")
    end

    test "a locked field is never suggested or filled", %{conn: conn, cd: cd} do
      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      assert has_element?(page, "#suggested-label")

      page |> element("#release-value-label-lock") |> render_click()

      {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
      refute has_element?(page, "#suggested-label")

      {:ok, fill, _html} = live(conn, ~p"/metadata/fill")
      refute has_element?(fill, ~s(input[value="#{cd.id}:label"]))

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
end
