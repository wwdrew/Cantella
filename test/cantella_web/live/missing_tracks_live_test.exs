defmodule CantellaWeb.MissingTracksLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.AudioFixtures
  import Cantella.AcquisitionFixtures

  alias Cantella.{ExternalLink, Library, Repo}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  setup :log_in_admin

  setup %{scope: scope, tmp_dir: dir} do
    {:ok, root} = Library.create_storage_root(scope, %{name: "Music", path: dir})

    audio_file!(Path.join([dir, "Horrorscope", "1.flac"]),
      tags: %{artist: "Overkill", album: "Horrorscope", title: "Coma", track: 1}
    )

    {:ok, _} = Library.start_scan(scope, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    release = Repo.one!(Release)

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz",
      external_id: Ecto.UUID.generate(),
      status: :linked,
      origin: :confirmed,
      details: %{
        "facts" => %{
          "tracks" => [
            %{"disc" => 1, "number" => 1, "title" => "Coma"},
            %{"disc" => 1, "number" => 2, "title" => "Infectious"}
          ]
        }
      }
    })

    %{release: release}
  end

  test "the Albums list shows releases with tracks missing", %{conn: conn, release: release} do
    {:ok, view, html} = live(conn, ~p"/releases?check=missing_tracks")

    assert html =~ "Releases with tracks missing"
    assert has_element?(view, ~s|a[href^="/releases/#{release.id}"]|)
  end

  test "say that's all you have, then undo it", %{conn: conn, release: release} do
    {:ok, view, _} = live(conn, ~p"/releases/#{release.id}?tab=issues")
    render_async(view)

    view |> element("#release-issues-#{release.id}-missing_tracks-toggle") |> render_click()
    assert render(view) =~ "Infectious"

    view |> element(~s|[phx-value-act="missing-accept"]|) |> render_click()
    render_async(view)
    assert has_element?(view, "#accepted-missing")

    view |> element("#missing-unaccept") |> render_click()
    refute has_element?(view, "#accepted-missing")
  end

  describe "searching for a complete copy" do
    setup %{scope: scope} do
      stub_acquisition()
      connect_prowlarr(scope)
      qbittorrent_fixture()
      :ok
    end

    test "one album, from its Issues line", %{conn: conn, release: release} do
      {:ok, view, _} = live(conn, ~p"/releases/#{release.id}?tab=issues")
      render_async(view)
      view |> element("#release-issues-#{release.id}-missing_tracks-toggle") |> render_click()

      view |> element(~s|[phx-value-act="missing-want"]|) |> render_click()
      render_async(view)

      assert render(view) =~ "Cantella is searching for a complete copy"
      assert %{release_id: id, held_quality: nil} = Repo.one!(Cantella.Acquisition.Wanted)
      assert id == release.id
    end

    test "all of them from the Albums list: look, confirm, undo", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/releases?check=missing_tracks")

      view |> element("#complete-preview") |> render_click()
      assert has_element?(view, "#complete-list", "Horrorscope")

      view |> element("#complete-confirm") |> render_click()
      assert has_element?(view, "#complete-done")
      assert [_] = Repo.all(Cantella.Acquisition.Wanted)

      view |> element("#complete-undo") |> render_click()
      assert Repo.all(Cantella.Acquisition.Wanted) == []
    end
  end
end
