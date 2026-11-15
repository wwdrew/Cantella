defmodule SongOrbitWeb.Catalogue.ArtistEditTest do
  use SongOrbitWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Library, Repo}
  alias SongOrbit.Catalogue.Artist

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    audio_file!(Path.join(dir, "Blackjazz/01.flac"),
      tags: %{artist: "Shinning", album: "Blackjazz", title: "A", track: "1"}
    )

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    %{artist: Repo.get_by!(Artist, name: "Shinning")}
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "renames an Artist after a preview, and its page follows live", %{
      conn: conn,
      artist: artist
    } do
      {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")

      assert {:error, {:live_redirect, %{to: to}}} =
               page |> element("#rename-artist") |> render_click()

      # A view of the Artist's page open while the rename is written.
      {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")

      {:ok, view, _html} = live(conn, to)
      view |> form("#artist-editor", name: "Shining") |> render_submit()
      assert has_element?(view, "#tag-preview", "1 file will change")
      assert has_element?(view, "#tag-preview", "Shining")

      {:error, {:live_redirect, _}} = view |> element("#write-tags") |> render_click()
      Oban.drain_queue(queue: :tags)

      assert render(page) =~ "Shining"
      refute render(page) =~ "Shinning"

      # Listed in Tag History as an Artist edit.
      {:ok, history, _html} = live(conn, ~p"/tags/history")
      assert render(history) =~ "Artist edit"
    end
  end

  test "Viewers can't rename", %{conn: conn, artist: artist} do
    %{conn: conn} = log_in_viewer(%{conn: conn})
    {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")
    refute has_element?(page, "#rename-artist")
    assert {:error, {:redirect, _}} = live(conn, ~p"/artists/#{artist.id}/edit")
  end
end
