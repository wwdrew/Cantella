defmodule CantellaWeb.Settings.MetadataRulesLiveTest do
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Casing, Library, Naming, Policies, Repo}
  alias Cantella.Library.StorageRoot

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    audio_file!(Path.join(dir, "rip/03 - Exit Sun.flac"),
      tags: %{artist: "Shining", album: "Blackjazz", title: "Exit Sun", track: "3"}
    )

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    %{root: root}
  end

  describe "as an Admin" do
    setup :log_in_admin

    test "chooses the Main source: MusicBrainz unless Discogs is picked", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/settings/metadata-rules")
      assert has_element?(page, "#main-source-form input[value=musicbrainz][checked]")

      page |> form("#main-source-form", main: "discogs") |> render_change()
      assert Cantella.Suggestions.MainSource.get() == "discogs"
      assert has_element?(page, "#main-source-form input[value=discogs][checked]")

      page |> form("#main-source-form", main: "musicbrainz") |> render_change()
      assert Cantella.Suggestions.MainSource.get() == "musicbrainz"
    end

    test "chooses how precise dates are kept", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/settings/metadata-rules")
      assert has_element?(page, "#date-style-form input[value=fullest][checked]")

      page |> form("#date-style-form", style: "year") |> render_change()
      assert Cantella.Suggestions.DateStyle.get() == "year"
      assert has_element?(page, "#date-style-form input[value=year][checked]")

      page |> form("#date-style-form", style: "fullest") |> render_change()
      assert Cantella.Suggestions.DateStyle.get() == "fullest"
    end

    test "chooses Title Case and its exceptions, and tries a title", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/settings/metadata-rules")
      assert has_element?(page, "#nav-metadata-rules")
      assert Casing.style() == :as_is
      refute has_element?(page, "#capitalisation-options")

      page |> form("#capitalisation-style-form", style: "title") |> render_change()
      assert Casing.style() == :title

      page
      |> form("#capitalisation-exceptions-form", exceptions: "deadmau5\nk.d. lang")
      |> render_submit()

      assert Casing.exceptions() == ["deadmau5", "k.d. lang"]

      page
      |> form("form[phx-change=sample]", sample: "deadmau5 live from hell")
      |> render_change()

      assert has_element?(page, "#capitalisation-sample-result", "deadmau5 Live From Hell")
    end

    test "previews the library's pattern as it's typed, and saves it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/metadata-rules")
      assert has_element?(view, "#library-preview", "Shining/Blackjazz/03 Exit Sun.flac")

      view
      |> form("#library-form", library: "%date%$if(%date%, - )%album%/%title%")
      |> render_change()

      assert has_element?(view, "#library-preview", "→ Blackjazz/Exit Sun.flac")

      view |> form("#library-form", library: "$foo(%title%)") |> render_change()
      assert has_element?(view, "#library-preview", "$foo isn't supported")

      view |> form("#library-form", library: "%album%/%title%") |> render_submit()
      assert Naming.library_pattern() == "%album%/%title%"
    end

    test "a Storage Root can have its own pattern", %{conn: conn, root: root} do
      {:ok, view, _html} = live(conn, ~p"/settings/metadata-rules")

      view
      |> form("#root-form-#{root.id}", pattern: "%artist% - %title%")
      |> render_submit()

      assert has_element?(view, "#root-preview-#{root.id}", "→ Shining - Exit Sun.flac")
      assert %StorageRoot{naming_pattern: "%artist% - %title%"} = Repo.reload!(root)
    end

    test "lists Policies, switches one on, and runs it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/metadata-rules")
      assert has_element?(view, "#policy-fill_agreed", "Fill empty fields where sources agree")
      refute Policies.enabled?("fill_agreed")

      view |> element("#policy-fill_agreed-toggle") |> render_click()
      assert Policies.enabled?("fill_agreed")

      view |> element("#policy-fill_agreed-run") |> render_click()
      html = render(view)
      assert html =~ "Nothing new to propose" or html =~ "Proposed"
    end
  end

  test "only Admins", %{conn: conn} do
    %{conn: conn} = log_in_editor(%{conn: conn})
    assert {:error, {:redirect, _}} = live(conn, ~p"/settings/metadata-rules")
  end
end
