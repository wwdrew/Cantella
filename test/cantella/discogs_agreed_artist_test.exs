defmodule Cantella.Discogs.AgreedArtistTest do
  # An album's credit names its artist even when no single edition is sure:
  # Discogs lists four editions of Foe's Bad Dream Hotline, all by "FOE (8)".
  use Cantella.DataCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures

  alias Cantella.{Discogs, Editions, Library}
  alias Cantella.Catalogue.{Artist, Release}

  @moduletag :tmp_dir

  defp scan!(dir, tags) do
    connect_discogs()
    admin = scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})

    for n <- [1, 2] do
      audio_file!(Path.join([dir, "bdh", "#{n}.flac"]),
        tags: Map.merge(tags, %{"title" => "T#{n}", "track" => "#{n}"}),
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  defp stub_editions(credits) do
    stub_discogs(fn
      %{request_path: "/database/search", query_string: query} = conn ->
        if query =~ "release_title" do
          results =
            for id <- [7001, 7002] do
              %{
                "id" => id,
                "type" => "release",
                "title" => "#{Enum.at(credits, 0)} - Bad Dream Hotline",
                "year" => "2012"
              }
            end

          Req.Test.json(conn, %{"results" => results})
        else
          Req.Test.json(conn, %{"results" => []})
        end

      %{request_path: "/releases/7001"} = conn ->
        Req.Test.json(conn, %{
          "id" => 7001,
          "artists" => [%{"id" => 2_383_815, "name" => Enum.at(credits, 0)}],
          "formats" => [%{"name" => "CD", "descriptions" => ["Album"]}],
          "tracklist" => []
        })

      conn ->
        answer(conn)
    end)
  end

  @tags %{"artist" => "Foe", "album_artist" => "Foe", "album" => "Bad Dream Hotline"}

  test "links the artist from the album's credit when no edition is sure", %{tmp_dir: dir} do
    scan!(dir, @tags)
    stub_editions(["FOE (8)"])
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

    foe = Repo.get_by!(Artist, name: "Foe")
    release = Repo.get_by!(Release, title: "Bad Dream Hotline")

    # Two editions, nothing to choose between them: the Editor still picks one.
    assert Editions.waiting?(Editions.search_for(release.id, "discogs"))
    assert Discogs.linked("release", release.id) == nil

    assert %{external_id: "2383815", name: "FOE (8)"} = Discogs.linked("artist", foe.id)
  end

  test "an artist named differently from the credit isn't linked", %{tmp_dir: dir} do
    scan!(dir, @tags)
    stub_editions(["Someone Else (3)"])
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

    assert Discogs.linked("artist", Repo.get_by!(Artist, name: "Foe").id) == nil
  end

  test "albums of an artist with no Discogs link are matched before the rest", %{tmp_dir: dir} do
    scan!(dir, @tags)
    release = Repo.get_by!(Release, title: "Bad Dream Hotline")

    Discogs.queue_edition(release.id, release.title, false)

    assert [%{priority: 1}] =
             all_enqueued(worker: Cantella.Discogs.Worker, args: %{"task" => "match_edition"})
  end
end
