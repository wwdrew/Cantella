defmodule CantellaWeb.Library.ImportLiveTest do
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Cantella.Library

  @moduletag :tmp_dir

  describe "as an Editor" do
    setup :log_in_editor

    setup %{tmp_dir: dir} do
      admin = Cantella.AccountsFixtures.scope_fixture(:admin)
      masters = Path.join(dir, "masters")
      File.mkdir_p!(masters)
      {:ok, root} = Library.create_storage_root(admin, %{name: "Masters", path: masters})
      {:ok, _} = Library.change_holds(admin, root, %{holds: "lossless"})
      %{masters: masters}
    end

    test "dropped files are kept in the right root and scanned", %{conn: conn, masters: masters} do
      {:ok, page, html} = live(conn, ~p"/library/import")
      assert html =~ "Masters"

      upload =
        file_input(page, "#import-form", :files, [
          %{name: "01 Song.flac", content: "flac-bytes", type: "audio/flac"}
        ])

      render_upload(upload, "01 Song.flac")
      page |> form("#import-form") |> render_submit()

      assert has_element?(page, "#import-result", "1 file")
      assert File.read!(Path.join([masters, "Incoming", "01 Song.flac"])) == "flac-bytes"
    end

    test "lossy and vinyl files are left out before they are uploaded", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/library/import")

      assert has_element?(page, "#skip-lossy[checked]")
      assert has_element?(page, "#skip-vinyl[checked]")

      # One at a time, each finished: the test client can't cancel one it
      # is still holding the rest of.
      for {name, type} <- [
            {"02 Song.mp3", "audio/mpeg"},
            {"Record LP side A.flac", "audio/flac"},
            {"03 Fine.flac", "audio/flac"}
          ] do
        upload =
          file_input(page, "#import-form", :files, [%{name: name, content: "x", type: type}])

        render_upload(upload, name)
      end

      page |> form("#import-form") |> render_change()

      assert has_element?(page, "#import-left-out", "02 Song.mp3: lossy (mp3)")
      assert has_element?(page, "#import-left-out", "the file name says vinyl")
      refute has_element?(page, "#import-entries", "02 Song.mp3")
      assert has_element?(page, "#import-entries", "03 Fine.flac")
    end

    test "unticking a filter keeps those files", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/library/import")
      page |> form("#import-form", %{"skip_lossy" => "false"}) |> render_change()
      refute has_element?(page, "#skip-lossy[checked]")

      upload =
        file_input(page, "#import-form", :files, [
          %{name: "02 Song.mp3", content: "mp3", type: "audio/mpeg"}
        ])

      render_upload(upload, "02 Song.mp3")
      page |> form("#import-form", %{"skip_lossy" => "false"}) |> render_change()

      assert has_element?(page, "#import-entries", "02 Song.mp3")
      refute has_element?(page, "#import-left-out")
    end

    test "a file that isn't audio is turned away", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/library/import")

      upload =
        file_input(page, "#import-form", :files, [
          %{name: "notes.txt", content: "hi", type: "text/plain"}
        ])

      render_upload(upload, "notes.txt")
      page |> form("#import-form") |> render_change()

      assert has_element?(page, "#import-turned-away", "notes.txt")
      refute has_element?(page, "#import-entries")
    end
  end

  test "a viewer is sent away", %{conn: conn} do
    %{conn: conn} = log_in_viewer(%{conn: conn})
    assert {:error, {:redirect, _}} = live(conn, ~p"/library/import")
  end
end
