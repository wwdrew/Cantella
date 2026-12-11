defmodule CantellaWeb.Catalogue.UnlinkEditionLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.AudioFixtures

  alias Cantella.{ExternalLink, MusicBrainz, Repo}
  alias Cantella.Catalogue.Release
  alias Cantella.Library.AudioFile

  setup :log_in_editor

  @moduletag :tmp_dir

  test "unlinking an edition says which tags go, removes them, and keeps the album",
       %{conn: conn, tmp_dir: dir} do
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)

    {:ok, root} =
      Cantella.Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- [1, 2] do
      audio_file!(Path.join([dir, "AIC", "#{n}.flac"]),
        tags: %{
          "artist" => "Alice in Chains",
          "album_artist" => "Alice in Chains",
          "album" => "Alice in Chains",
          "date" => "1995",
          "track" => to_string(n),
          "title" => "T#{n}",
          "CATALOGNUMBER" => "67248",
          "LABEL" => "Columbia"
        },
        seconds: 0.1
      )
    end

    {:ok, _} = Cantella.Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    release = Repo.one!(Release)

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz",
      external_id: Ecto.UUID.generate(),
      name: "Alice in Chains",
      status: :linked,
      origin: :matched,
      details: %{
        "facts" => %{"album" => "Alice in Chains", "release_group_mbid" => "g-aic"}
      }
    })

    {:ok, view, _} = live(conn, ~p"/releases/#{release.id}?tab=sources")
    view |> element("#musicbrainz-unlink") |> render_click()

    assert has_element?(view, "#unlink-ask", "removed from the files")
    assert has_element?(view, "#unlink-ask", "Catalogue number")
    assert has_element?(view, "#unlink-ask", "67248")

    view |> form("#unlink-ask") |> render_submit()
    Oban.drain_queue(queue: :tags, with_recursion: true)

    assert %ExternalLink{external_id: "g-aic"} = MusicBrainz.Albums.linked(release.id)
    assert MusicBrainz.linked("release", release.id) == nil

    for file <- Repo.all(AudioFile) do
      values = Cantella.Tagging.file_values(file)
      assert values.catalog_number in [nil, ""]
      assert values.label in [nil, ""]
    end
  end
end
