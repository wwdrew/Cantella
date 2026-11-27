defmodule CantellaWeb.WantedLiveTest do
  use CantellaWeb.ConnCase, async: true
  use Oban.Testing, repo: Cantella.Repo

  import Phoenix.LiveViewTest

  alias Cantella.Acquisition.{Wanted, Worker}
  alias Cantella.Catalogue.Artist
  alias Cantella.Repo

  setup do
    artist = Repo.insert!(%Artist{name: "Overkill", name_key: "overkill"})

    wanted =
      Repo.insert!(%Wanted{
        artist_id: artist.id,
        source: "discogs",
        item_type: "master",
        item_id: "106101",
        title: "Feel the Fire"
      })

    %{wanted: wanted}
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "can't start a search, even by sending the event", %{conn: conn, wanted: wanted} do
      {:ok, view, _html} = live(conn, ~p"/wanted")
      assert render(view) =~ "Feel the Fire"

      render_hook(view, "search", %{"id" => wanted.id})

      refute_enqueued(worker: Worker, args: %{"task" => "search_wanted"})
    end
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "Find on an artist searches for just their albums", %{conn: conn, wanted: wanted} do
      other = Repo.insert!(%Artist{name: "Anthrax", name_key: "anthrax"})

      mine =
        Repo.insert!(%Wanted{
          artist_id: other.id,
          source: "discogs",
          item_type: "master",
          item_id: "1",
          title: "Among the Living"
        })

      {:ok, view, _html} = live(conn, ~p"/wanted")
      assert has_element?(view, "#search-artist-#{other.id}", "Find")
      render_hook(view, "search-artist", %{"id" => other.id})

      assert_enqueued(worker: Worker, args: %{"task" => "search_wanted", "wanted_id" => mine.id})

      refute_enqueued(
        worker: Worker,
        args: %{"task" => "search_wanted", "wanted_id" => wanted.id}
      )
    end

    test "searches for one Wanted entry", %{conn: conn, wanted: wanted} do
      {:ok, view, _html} = live(conn, ~p"/wanted")

      assert render_hook(view, "search", %{"id" => wanted.id}) =~ "Searching for Feel the Fire."

      assert_enqueued(
        worker: Worker,
        args: %{"task" => "search_wanted", "wanted_id" => wanted.id}
      )
    end

    test "groups the albums under each artist, with a count", %{conn: conn, wanted: wanted} do
      other = Repo.insert!(%Artist{name: "Anthrax", name_key: "anthrax"})

      for {id, title} <- [{"1", "Spreading the Disease"}, {"2", "Among the Living"}] do
        Repo.insert!(%Wanted{
          artist_id: other.id,
          source: "discogs",
          item_type: "master",
          item_id: id,
          title: title
        })
      end

      {:ok, view, _html} = live(conn, ~p"/wanted")
      assert has_element?(view, "#wanted-artist-#{other.id} summary", "Anthrax")
      assert has_element?(view, "#wanted-artist-#{other.id} summary", "2 albums")
      assert has_element?(view, "#wanted-artist-#{wanted.artist_id} summary", "1 album")
      assert has_element?(view, "#wanted-artist-#{other.id} li", "Among the Living")
      assert has_element?(view, "#wanted-expand")
    end

    test "an entry that's gone is told, not a crash", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/wanted")
      assert render_hook(view, "search", %{"id" => Ecto.UUID.generate()}) =~ "no longer Wanted"
    end
  end
end
