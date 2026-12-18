defmodule Cantella.Discogs.MastersTest do
  # The token is app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.DiscogsFixtures

  alias Cantella.Catalogue.{Artist, Recording, Release, Track}
  alias Cantella.Discogs.Masters
  alias Cantella.Repo

  setup do
    connect_discogs()

    stub_discogs(fn
      %Plug.Conn{request_path: "/masters/500"} = conn ->
        Req.Test.json(conn, %{
          "id" => 500,
          "title" => "Facelift",
          "year" => 1990,
          "genres" => ["Rock"],
          "styles" => ["Grunge"],
          "artists" => [%{"name" => "Alice In Chains", "anv" => "", "join" => ""}],
          "tracklist" => [
            %{"position" => "1", "title" => "We Die Young", "type_" => "track"},
            %{"position" => "2", "title" => "Man In The Box", "type_" => "track"}
          ]
        })

      conn ->
        answer(conn)
    end)

    artist = Repo.insert!(%Artist{name: "Alice in Chains", name_key: "alice in chains"})
    {:ok, artist: artist}
  end

  defp release!(artist, title, track_count) do
    release =
      Repo.insert!(%Release{
        title: title,
        artist_id: artist.id,
        grouping_key: "k|#{title}|#{System.unique_integer([:positive])}"
      })

    for n <- 1..track_count do
      recording = Repo.insert!(%Recording{title: "T#{n}", artist_id: artist.id})

      Repo.insert!(%Track{
        release_id: release.id,
        recording_id: recording.id,
        title: "T#{n}",
        track_number: n,
        disc_number: 1,
        position_key: "1-#{n}"
      })
    end

    release
  end

  test "links the Master with its album facts and tracklist, never an edition's details", %{
    artist: artist
  } do
    release = release!(artist, "Facelift", 2)
    assert :ok = Masters.perform(release.id, "500")

    assert %{external_id: "500", name: "Facelift", details: %{"facts" => facts}} =
             Masters.linked(release.id)

    assert facts["original_date"] == "1990"
    assert facts["genre"] == ["Grunge"]
    assert [%{"title" => "We Die Young", "number" => 1}, _] = facts["tracks"]
    refute Map.has_key?(facts, "label")
    refute Map.has_key?(facts, "catalog_number")
    refute Map.has_key?(facts, "barcode")
  end

  test "only an Editor can unlink a Master", %{artist: artist} do
    release = release!(artist, "Facelift", 2)
    assert :ok = Masters.perform(release.id, "500")

    assert {:error, :unauthorized} = Masters.unlink(scope_fixture(:viewer), release.id)
    assert Masters.linked(release.id)

    assert :ok = Masters.unlink(scope_fixture(:editor), release.id)
    assert Masters.linked(release.id) == nil
  end

  test "leaves the tracklist out when the Master lists a different number of tracks", %{
    artist: artist
  } do
    release = release!(artist, "Facelift", 3)
    assert :ok = Masters.perform(release.id, "500")
    assert %{details: %{"facts" => facts}} = Masters.linked(release.id)
    assert facts["album"] == "Facelift"
    refute Map.has_key?(facts, "tracks")
  end

  test "won't link a Master whose title isn't the Release's", %{artist: artist} do
    release = release!(artist, "Dirt", 2)
    assert :ok = Masters.perform(release.id, "500")
    assert Masters.linked(release.id) == nil
  end

  test "asks for the Master every viable edition belongs to, or none when they differ", %{
    artist: artist
  } do
    release = release!(artist, "Facelift", 2)
    queued = fn -> Repo.all(Oban.Job) |> Enum.filter(&(&1.args["task"] == "master_link")) end

    Masters.link_agreed(release, [%{master_id: 500}, %{master_id: 500}])
    assert [%{args: %{"master_id" => "500"}}] = queued.()

    Repo.delete_all(Oban.Job)
    Masters.link_agreed(release, [%{master_id: 500}, %{master_id: 600}, %{master_id: 0}])
    assert queued.() == []
  end

  test "looks again, in the background, at searches still waiting or empty, but not turned-down ones",
       %{artist: artist} do
    waiting = release!(artist, "Facelift", 2)
    turned_down = release!(artist, "Dirt", 2)
    linked = release!(artist, "Jar of Flies", 2)

    for {r, outcome, dismissed} <- [
          {waiting, :waiting, nil},
          {turned_down, :waiting, DateTime.utc_now(:second)},
          {linked, :waiting, nil}
        ] do
      Repo.insert!(%Cantella.Editions.Search{
        release_id: r.id,
        source: "discogs",
        outcome: outcome,
        dismissed_at: dismissed
      })
    end

    Repo.insert!(%Cantella.ExternalLink{
      subject_type: "release",
      subject_id: linked.id,
      source: "discogs",
      external_id: "1",
      status: :linked,
      origin: :confirmed
    })

    assert Cantella.Editions.look_again_all(["discogs"]) == 1

    assert [%{args: %{"release_id" => id, "asked" => false}}] =
             Repo.all(Oban.Job) |> Enum.filter(&(&1.args["task"] == "match_edition"))

    assert id == waiting.id
  end

  # Overkill's Horrorscope: searched while it was one disc-image file, every
  # edition was turned down on its 11 tracks; split, it's searched again.
  test "a release whose files changed is searched again when its choices were turned down on track count",
       %{artist: artist} do
    split = release!(artist, "Facelift", 2)
    same = release!(artist, "Dirt", 2)
    untouched = release!(artist, "Jar of Flies", 2)

    for {r, disagrees} <- [
          {split, ["tracks"]},
          {same, ["catalog_number"]},
          {untouched, ["tracks"]}
        ] do
      search =
        Repo.insert!(%Cantella.Editions.Search{
          release_id: r.id,
          source: "discogs",
          outcome: :waiting
        })

      Repo.insert!(%Cantella.Editions.Candidate{
        search_id: search.id,
        external_id: "1",
        title: r.title,
        disagrees: disagrees,
        position: 0
      })
    end

    assert Cantella.Editions.look_again_changed([split.id, same.id]) == 1

    assert [%{args: %{"release_id" => id, "asked" => false}}] =
             Repo.all(Oban.Job) |> Enum.filter(&(&1.args["task"] == "match_edition"))

    assert id == split.id
    assert Cantella.Editions.look_again_changed([]) == 0
  end
end
