defmodule CantellaWeb.DiscoverLiveTest do
  # The token is app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Acquisition.Wanted
  alias Cantella.Catalogue.ReleaseGroup

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    # Deezer's similar artists have their own tests.
    Cantella.Settings.put("deezer_enabled", false)
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- [1, 2] do
      audio_file!(Path.join([dir, "blackjazz", "#{n}.flac"]),
        tags: %{
          artist: "Shining",
          album_artist: "Shining",
          album: "Blackjazz",
          discogs: "2131338",
          title: "T#{n}",
          track: n
        },
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

    # As if the list was first fetched yesterday, and a refresh since found these.
    yesterday = DateTime.add(DateTime.utc_now(), -1, :day)

    Repo.update_all(from(g in ReleaseGroup, where: g.listed == true),
      set: [first_seen_at: yesterday]
    )

    Repo.update_all(
      from(g in ReleaseGroup,
        where: g.listed == true and g.title in ["One One One", "Live Blackjazz"]
      ),
      set: [first_seen_at: DateTime.utc_now()]
    )

    one = Repo.get_by!(ReleaseGroup, title: "One One One", listed: true)
    live = Repo.get_by!(ReleaseGroup, title: "Live Blackjazz", listed: true)

    one_link =
      Repo.get_by!(Cantella.ExternalLink,
        subject_type: "release_group",
        subject_id: one.id,
        source: "discogs",
        status: :linked
      )

    live_link =
      Repo.get_by!(Cantella.ExternalLink,
        subject_type: "release_group",
        subject_id: live.id,
        source: "discogs",
        status: :linked
      )

    %{
      one: "#new-#{one_link.details["resource"]}-#{one_link.external_id}",
      live: "#new-#{live_link.details["resource"]}-#{live_link.external_id}"
    }
  end

  defp shining_id, do: Repo.get_by!(Cantella.Catalogue.Artist, name: "Shining").id

  defp count(view) do
    view |> find_live_child("discover-count-live") |> render()
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "lists what newly appeared, with the count on the menu", %{conn: conn, one: one} do
      {:ok, view, _html} = live(conn, ~p"/discover?tab=new")

      assert has_element?(view, "#nav-discover[aria-current=page]")
      assert has_element?(view, "#tab-new", "2")
      assert has_element?(view, one, "One One One")
      refute has_element?(view, "#new-master-227594")
      assert count(view) =~ "2"
    end

    test "Want and Seen take an album out of New", %{
      conn: conn,
      one: one,
      live: live
    } do
      {:ok, view, _html} = live(conn, ~p"/discover?tab=new")

      view |> element("#{one} button", "Want") |> render_click()
      assert render(view) =~ "Wanted: searching for One One One."
      refute has_element?(view, one)
      assert Repo.get_by(Wanted, title: "One One One")

      view |> element("#{live} button", "Seen") |> render_click()
      refute has_element?(view, live)
      assert has_element?(view, "#new-empty")
      refute has_element?(view, "#see-all")
    end

    test "Mark all seen clears New", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/discover?tab=new")
      view |> element("#see-all") |> render_click()
      assert has_element?(view, "#new-empty")
    end

    test "Not interested hides it", %{conn: conn, live: live} do
      {:ok, view, _html} = live(conn, ~p"/discover?tab=new")
      view |> element("#{live} button", "Not interested") |> render_click()
      refute has_element?(view, live)
    end
  end

  describe "Gaps, as an Editor" do
    setup :log_in_editor

    test "lists each artist's missing albums, to Want", %{conn: conn, one: one} do
      {:ok, view, _html} = live(conn, ~p"/discover?tab=gaps")
      assert has_element?(view, "#tab-gaps.tab-active")
      render_async(view)

      gap = String.replace(one, "#new-", "#gap-")
      assert has_element?(view, "#gaps .gaps-score", "1 of 7")
      assert has_element?(view, gap, "One One One")
      refute has_element?(view, "#gap-master-227594")

      view |> element("#{gap} button", "Want") |> render_click()
      render_async(view)
      assert has_element?(view, gap, "Wanted")
      refute has_element?(view, "#{gap} button")
    end
  end

  describe "Related, as an Editor" do
    setup :log_in_editor

    test "lists related artists with why, to Want or dismiss", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/discover")
      assert has_element?(view, "#related li", "Jørgen Munkeby")
      assert has_element?(view, "#related-group-#{shining_id()} h2", "Shining")
      assert has_element?(view, "#related .related-reasons", "Member of them (Discogs)")

      assert has_element?(
               view,
               ~s|#related a[href="/artists/add?name=J%C3%B8rgen+Munkeby"]|,
               "Want"
             )

      view
      |> element("#related li:first-child button", "Not interested")
      |> render_click()

      assert render(view) =~ "be suggested again"
      refute has_element?(view, "#related li", "Jørgen Munkeby")
      assert has_element?(view, "#related li", "Torstein Lofthus")
    end

    test "narrows to relationships or similar artists", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/discover")
      view |> element("#related-show-similar") |> render_click()
      assert has_element?(view, "#related-show-similar.btn-active")
      assert has_element?(view, "#related-empty")

      view |> element("#related-show-relationships") |> render_click()
      assert has_element?(view, "#related li", "Jørgen Munkeby")
    end
  end

  describe "Related, with many artists" do
    setup :log_in_editor

    test "shows ten of your artists at first, and more on request", %{conn: conn} do
      for n <- 1..15 do
        artist =
          Repo.insert!(%Cantella.Catalogue.Artist{name: "Mine #{n}", name_key: "mine #{n}"})

        Repo.insert!(%Cantella.Discover.RelatedArtist{
          artist_id: artist.id,
          source: "discogs",
          relation: "member",
          name: "Theirs #{n}",
          discogs_id: "9#{n}"
        })
      end

      {:ok, view, _html} = live(conn, ~p"/discover")
      assert has_element?(view, "#related-summary")
      assert render(view) |> String.split(~s(id="related-group-)) |> length() == 11
      assert has_element?(view, "#related-more-groups")

      view |> element("#related-more-groups") |> render_click()
      assert render(view) |> String.split(~s(id="related-group-)) |> length() > 11
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "sees New without the buttons", %{conn: conn, one: one} do
      {:ok, view, _html} = live(conn, ~p"/discover?tab=new")
      assert has_element?(view, one)
      refute has_element?(view, "#{one} button")
      refute has_element?(view, "#see-all")
    end
  end
end
