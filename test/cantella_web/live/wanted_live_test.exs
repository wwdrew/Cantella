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

    test "searches for one Wanted entry", %{conn: conn, wanted: wanted} do
      {:ok, view, _html} = live(conn, ~p"/wanted")

      assert render_hook(view, "search", %{"id" => wanted.id}) =~ "Searching for Feel the Fire."

      assert_enqueued(
        worker: Worker,
        args: %{"task" => "search_wanted", "wanted_id" => wanted.id}
      )
    end

    test "an entry that's gone is told, not a crash", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/wanted")
      assert render_hook(view, "search", %{"id" => Ecto.UUID.generate()}) =~ "no longer Wanted"
    end
  end
end
