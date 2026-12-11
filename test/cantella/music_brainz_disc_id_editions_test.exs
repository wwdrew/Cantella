defmodule Cantella.MusicBrainz.DiscIdEditionsTest do
  # The contact is app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.MusicBrainzFixtures

  alias Cantella.{ExternalLink, MusicBrainz, Repo}
  alias Cantella.Catalogue.{Artist, Recording, Release, Track}
  alias Cantella.Editions.{Candidate, Search}
  alias Cantella.MusicBrainz.{DiscIds, Editions}
  alias Cantella.RipLogs.{Databases, Log}

  @disc1 [
    %{"track" => 1, "start" => 0, "end" => 14_999},
    %{"track" => 2, "start" => 15_000, "end" => 29_999}
  ]
  @disc2 [
    %{"track" => 1, "start" => 0, "end" => 19_999},
    %{"track" => 2, "start" => 20_000, "end" => 39_999}
  ]

  setup do
    connect_musicbrainz()
    artist = Repo.insert!(%Artist{name: "Overkill", name_key: "overkill"})
    {:ok, artist: artist}
  end

  defp release!(artist, attrs \\ %{}, discs \\ [@disc1]) do
    release =
      Repo.insert!(
        struct(
          %Release{
            title: "Horrorscope",
            artist_id: artist.id,
            grouping_key: "k|#{System.unique_integer([:positive])}"
          },
          attrs
        )
      )

    for {toc, disc} <- Enum.with_index(discs, 1), n <- 1..length(toc) do
      recording = Repo.insert!(%Recording{title: "T#{disc}-#{n}", artist_id: artist.id})

      Repo.insert!(%Track{
        release_id: release.id,
        recording_id: recording.id,
        title: "T#{disc}-#{n}",
        track_number: n,
        disc_number: disc,
        position_key: "#{disc}-#{n}"
      })
    end

    for {toc, disc} <- Enum.with_index(discs, 1) do
      Repo.insert!(%Log{
        release_id: release.id,
        path: "/lossless/Horrorscope/disc#{disc}.log",
        ripper: "XLD",
        signature: :signed,
        toc: toc,
        audio_tracks: length(toc),
        disc_number: disc
      })
    end

    Repo.insert!(%Search{release_id: release.id, source: "musicbrainz"})
    release
  end

  defp mb_release(id, catno, tracks) do
    %{
      "id" => id,
      "title" => "Horrorscope",
      "date" => "1991",
      "label-info" => [%{"catalog-number" => catno, "label" => %{"name" => "MMG"}}],
      "media" => [%{"position" => 1, "format" => "CD", "track-count" => tracks}],
      "artist-credit" => [%{"name" => "Overkill", "artist" => %{"name" => "Overkill"}}]
    }
  end

  # Answers each disc ID with its releases; anything else as not found.
  defp answer_discs(by_toc) do
    ids =
      Map.new(by_toc, fn {toc, releases} ->
        {Databases.musicbrainz_disc_id(toc, nil), releases}
      end)

    stub_musicbrainz(fn conn ->
      case conn.request_path do
        "/ws/2/discid/" <> id when is_map_key(ids, id) ->
          Req.Test.json(conn, %{"id" => id, "releases" => ids[id]})

        "/ws/2/discid/" <> _ ->
          conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{"error" => "Not found"})

        "/ws/2/release" ->
          Req.Test.json(conn, %{"release-count" => 0, "releases" => []})

        _ ->
          answer(conn)
      end
    end)
  end

  defp linked(release), do: MusicBrainz.linked("release", release.id)

  defp candidates(release) do
    Repo.all(
      from c in Candidate,
        join: s in assoc(c, :search),
        where: s.release_id == ^release.id,
        order_by: c.position
    )
  end

  test "a disc MusicBrainz knows links its release by itself", %{artist: artist} do
    answer_discs(%{@disc1 => [mb_release("r-jp", "AMCY-287", 2)]})
    release = release!(artist)

    Editions.perform(release.id, false)

    assert %ExternalLink{external_id: "r-jp", origin: :disc_id} = linked(release)
  end

  test "pressings sharing the disc: the catalogue number picks one", %{artist: artist} do
    answer_discs(%{
      @disc1 => [mb_release("r-us", "7 91466-2", 2), mb_release("r-jp", "AMCY-287", 2)]
    })

    release = release!(artist, %{catalog_number: "AMCY-287"})
    Editions.perform(release.id, false)

    assert %ExternalLink{external_id: "r-jp"} = linked(release)
  end

  test "pressings sharing the disc, nothing to tell them apart: an Editor chooses", %{
    artist: artist
  } do
    answer_discs(%{
      @disc1 => [mb_release("r-us", "7 91466-2", 2), mb_release("r-jp", "AMCY-287", 2)]
    })

    release = release!(artist)
    Editions.perform(release.id, false)

    refute linked(release)
    assert [a, b] = candidates(release)
    assert "disc_id" in a.agrees and "disc_id" in b.agrees
  end

  test "a two-disc set is the release both discs are on", %{artist: artist} do
    answer_discs(%{
      @disc1 => [mb_release("r-set", "X-1", 4), mb_release("r-other", "X-2", 4)],
      @disc2 => [mb_release("r-set", "X-1", 4)]
    })

    release = release!(artist, %{}, [@disc1, @disc2])
    Editions.perform(release.id, false)

    assert %ExternalLink{external_id: "r-set"} = linked(release)
  end

  test "with no log, or a disc MusicBrainz doesn't know, the searches run as before", %{
    artist: artist
  } do
    answer_discs(%{})
    release = release!(artist, %{}, [])
    Editions.perform(release.id, false)
    refute linked(release)

    logged = release!(artist)
    Editions.perform(logged.id, false)
    refute linked(logged)
    assert %Search{outcome: :none} = Repo.get_by(Search, release_id: logged.id)
  end

  describe "a Release already linked" do
    defp link!(release, id) do
      MusicBrainz.insert_link!("release", release.id, id, "Horrorscope", :linked, :matched)
    end

    test "its disc on another release is a conflict to settle, from the rip log", %{
      artist: artist
    } do
      answer_discs(%{@disc1 => [mb_release("r-jp", "AMCY-287", 2)]})
      release = release!(artist)
      link!(release, "r-us")

      assert [{id, "Horrorscope"}] = DiscIds.unchecked()
      assert id == release.id
      assert :ok = DiscIds.check(release.id)

      assert %ExternalLink{external_id: "r-us"} = linked(release)

      assert %ExternalLink{external_id: "r-jp", origin: :disc_id} =
               MusicBrainz.conflict("release", release.id)

      assert DiscIds.unchecked() == []
    end

    test "nothing to settle when the disc agrees, or MusicBrainz doesn't know it", %{
      artist: artist
    } do
      answer_discs(%{@disc1 => [mb_release("r-jp", "AMCY-287", 2)]})
      agrees = release!(artist)
      link!(agrees, "r-jp")
      assert :ok = DiscIds.check(agrees.id)
      refute MusicBrainz.conflict("release", agrees.id)

      unknown = release!(artist, %{}, [@disc2])
      link!(unknown, "r-us")
      assert :ok = DiscIds.check(unknown.id)
      refute MusicBrainz.conflict("release", unknown.id)
      assert DiscIds.unchecked() == []
    end

    test "a disc release turned down before isn't offered again", %{artist: artist} do
      answer_discs(%{@disc1 => [mb_release("r-jp", "AMCY-287", 2)]})
      release = release!(artist)
      link!(release, "r-us")
      MusicBrainz.insert_link!("release", release.id, "r-jp", "Horrorscope", :rejected, :disc_id)

      assert :ok = DiscIds.check(release.id)
      refute MusicBrainz.conflict("release", release.id)
    end
  end

  test "a link the disc ID made says so", %{artist: artist} do
    answer_discs(%{@disc1 => [mb_release("r-jp", "AMCY-287", 2)]})
    release = release!(artist)
    Editions.perform(release.id, false)
    assert %ExternalLink{origin: :disc_id} = linked(release)
  end
end
