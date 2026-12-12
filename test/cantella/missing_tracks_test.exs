defmodule Cantella.MissingTracksTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{ExternalLink, Issues, Library}
  alias Cantella.Catalogue.{MissingTracks, Release}
  alias Cantella.Editions.{Candidate, Search}
  alias Cantella.Library.AudioFile

  @moduletag :tmp_dir

  @titles ["Coma", "Infectious", "Blood Money", "Thanx for Nothin'"]

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})
    %{admin: admin, editor: scope_fixture(:editor), root: root, dir: dir}
  end

  # Horrorscope, holding the tracks numbered `numbers`.
  defp held(%{admin: admin, root: root, dir: dir}, numbers, titles \\ @titles) do
    for n <- numbers do
      audio_file!(Path.join([dir, "Horrorscope", "#{n}.flac"]),
        tags: %{
          artist: "Overkill",
          album_artist: "Overkill",
          album: "Horrorscope",
          title: Enum.at(titles, n - 1),
          track: n
        },
        seconds: 0.1 * n
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Repo.one!(Release)
  end

  defp tracks(titles) do
    for {title, n} <- Enum.with_index(titles, 1),
        do: %{"disc" => 1, "number" => n, "title" => title}
  end

  defp link!(release, source, titles) do
    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: source,
      external_id: Ecto.UUID.generate(),
      name: release.title,
      status: :linked,
      origin: :confirmed,
      details: %{"facts" => if(titles, do: %{"tracks" => tracks(titles)}, else: %{})}
    })
  end

  defp numbers(release), do: Enum.map(MissingTracks.for_release(release.id), & &1.number)

  test "the tracks the linked edition lists and no file holds are missing", context do
    release = held(context, [1, 2, 4])
    link!(release, "musicbrainz", @titles)

    assert [%{disc: 1, number: 3, title: "Blood Money"}] = MissingTracks.for_release(release.id)
    assert MissingTracks.release_ids() == [release.id]

    assert {:ok, [%{stage: :shape, problems: problems}]} =
             Issues.by_release(context.editor, [release.id])

    assert %{count: 1, stage: :shape} = Enum.find(problems, &(&1.kind == :missing_tracks))
  end

  test "all there, nothing is said", context do
    release = held(context, [1, 2, 3, 4])
    link!(release, "musicbrainz", @titles)

    assert MissingTracks.for_release(release.id) == []
  end

  test "with no link there's no list to compare against", context do
    release = held(context, [1, 2, 4])
    assert MissingTracks.for_release(release.id) == []
  end

  test "differently worded titles in the same places aren't missing", context do
    release = held(context, [1, 2, 3, 4], ["Coma", "Infectious (remaster)", "Blood $", "Thanx"])
    link!(release, "musicbrainz", @titles)

    assert MissingTracks.for_release(release.id) == []
  end

  test "a bonus track doesn't hide a missing one", context do
    release = held(context, [1, 2, 4, 5], @titles ++ ["Bonus"])
    link!(release, "musicbrainz", @titles)

    assert numbers(release) == [3]
  end

  test "a file with no number and another title could be the missing one", context do
    release = held(context, [1, 2, 4])
    link!(release, "musicbrainz", @titles)

    audio_file!(Path.join([context.dir, "Horrorscope", "x.flac"]),
      tags: %{
        artist: "Overkill",
        album_artist: "Overkill",
        album: "Horrorscope",
        title: "Blood $"
      },
      seconds: 0.7
    )

    {:ok, _} = Library.start_scan(context.admin, context.root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    assert MissingTracks.for_release(release.id) == []
  end

  test "a file that's gone missing is a missing track", context do
    release = held(context, [1, 2, 3, 4])
    link!(release, "musicbrainz", @titles)

    Repo.get_by!(AudioFile, relative_path: "Horrorscope/2.flac")
    |> Ecto.Changeset.change(missing_since: DateTime.utc_now(:second))
    |> Repo.update!()

    assert numbers(release) == [2]
  end

  test "with only the album linked, the shortest edition seen decides", context do
    release = held(context, [1, 2])
    link = link!(release, "musicbrainz_album", nil)
    assert MissingTracks.for_release(release.id) == []

    search =
      Repo.insert!(%Search{
        release_id: release.id,
        source: "musicbrainz",
        searched_at: DateTime.utc_now(:second)
      })

    for {titles, position} <- [{@titles ++ ["Bonus"], 1}, {@titles, 2}] do
      Repo.insert!(%Candidate{
        search_id: search.id,
        external_id: Ecto.UUID.generate(),
        title: "Horrorscope",
        tracklist: tracks(titles),
        album: %{"release_group_mbid" => link.external_id},
        position: position
      })
    end

    assert numbers(release) == [3, 4]
  end

  # A Release holding `tracks`, as `{disc, number, title}`, under `folder`.
  defp disc(%{admin: admin, root: root, dir: dir}, folder, album, tracks, date \\ "1991") do
    for {disc, n, title} <- tracks do
      audio_file!(Path.join([dir, folder, "#{disc}-#{n}.flac"]),
        tags: %{
          artist: "Overkill",
          album_artist: "Overkill",
          album: album,
          title: title,
          track: n,
          disc: disc,
          date: date
        },
        seconds: 0.1 * n + disc
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Repo.all(from r in Release, where: r.title == ^album)
  end

  defp two_discs(one, two) do
    for {titles, disc} <- [{one, 1}, {two, 2}], {title, n} <- Enum.with_index(titles, 1) do
      %{"disc" => disc, "number" => n, "title" => title}
    end
  end

  defp link_list!(release, list, external_id \\ Ecto.UUID.generate()) do
    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz",
      external_id: external_id,
      status: :linked,
      origin: :confirmed,
      details: %{"facts" => %{"tracks" => list}}
    })
  end

  test "a disc with nothing held is one line", context do
    [release] = disc(context, "h", "Horrorscope", [{1, 1, "Coma"}, {1, 2, "Infectious"}])
    link_list!(release, two_discs(["Coma", "Infectious"], ["Demo One", "Demo Two"]))

    assert [%{disc: 2, number: nil, title: "All 2 tracks of disc 2"}] =
             MissingTracks.for_release(release.id)
  end

  test "a disc repeating songs already held isn't missing", context do
    [release] = disc(context, "h", "Horrorscope", [{1, 1, "Coma"}, {1, 2, "Infectious"}])
    link_list!(release, two_discs(["Coma", "Infectious"], ["Coma", "Infectious"]))

    assert MissingTracks.for_release(release.id) == []
  end

  test "accents, a letter and what's in brackets don't make a track missing", context do
    titles = ["Donde Esta La Pollo", "Take Me Nowhere", "Home Again (Auckland 21.01.00)"]

    [release] =
      disc(context, "h", "Horrorscope", for({t, n} <- Enum.with_index(titles, 1), do: {2, n, t}))

    link_list!(release, [
      %{"disc" => 1, "number" => 3, "title" => "Dondé Esta La Pollo"},
      %{"disc" => 1, "number" => 1, "title" => "Takes Me Nowhere"},
      %{"disc" => 1, "number" => 2, "title" => "Home Again (2000-01-21: Auckland)"}
    ])

    assert MissingTracks.for_release(release.id) == []
  end

  test "a file counts for its own disc before another with the same song", context do
    [release] = disc(context, "h", "Horrorscope", [{2, 1, "Coma"}, {2, 2, "Infectious"}])
    link_list!(release, two_discs(["Coma (demo)", "Infectious (demo)"], ["Coma", "Infectious"]))

    assert [%{disc: 1, number: nil}] = MissingTracks.for_release(release.id)
  end

  test "silence and untitled hidden tracks aren't asked after", context do
    [release] = disc(context, "h", "Horrorscope", [{1, 1, "Coma"}])

    link_list!(release, [
      %{"disc" => 1, "number" => 1, "title" => "Coma"},
      %{"disc" => 1, "number" => 2, "title" => "[silence]"},
      %{"disc" => 1, "number" => 3, "title" => "Untitled"}
    ])

    assert MissingTracks.for_release(release.id) == []
  end

  test "discs held as separate Releases are counted together", context do
    disc(context, "born/CD1", "Born Into This", [{1, 1, "Citizens"}])
    releases = disc(context, "born/CD2", "Born Into This", [{2, 1, "Stand Alone"}], "2007")
    list = two_discs(["Citizens"], ["Stand Alone"])

    for release <- releases do
      link_list!(release, list, "7d3aedc5-c84c-42bc-a01e-9272cb9f493a")
      assert MissingTracks.for_release(release.id) == []
    end
  end

  test "same-titled Releases in other folders are separate copies", context do
    disc(context, "mono", "Born Into This", [{1, 1, "Citizens"}])
    releases = disc(context, "bonus", "Born Into This", [{2, 1, "Stand Alone"}], "2007")
    list = two_discs(["Citizens"], ["Stand Alone"])
    assert length(releases) == 2
    for release <- releases, do: link_list!(release, list, "7d3aedc5-c84c-42bc-a01e-9272cb9f493a")

    assert length(MissingTracks.release_ids()) == length(releases)
  end

  test "an edition shared by differently titled Releases is a box set", context do
    [a] = disc(context, "a", "Animals", [{1, 1, "Dogs"}])
    b = disc(context, "w", "The Wall", [{1, 1, "Mother"}]) |> hd()
    list = two_discs(["Dogs", "Sheep"], ["Mother", "Hey You"])
    id = Ecto.UUID.generate()
    link_list!(a, list, id)
    link_list!(b, list, id)

    assert MissingTracks.release_ids() == []
  end

  test "an Editor accepts the gap until something else goes missing", context do
    release = held(context, [1, 2, 4])
    link!(release, "musicbrainz", @titles)

    assert {:error, :unauthorized} = MissingTracks.accept(scope_fixture(:viewer), release.id)
    assert :ok = MissingTracks.accept(context.editor, release.id)
    assert MissingTracks.for_release(release.id) == []
    assert MissingTracks.release_ids() == []
    assert [%{number: 3}] = MissingTracks.accepted(release.id)

    Repo.get_by!(AudioFile, relative_path: "Horrorscope/4.flac")
    |> Ecto.Changeset.change(missing_since: DateTime.utc_now(:second))
    |> Repo.update!()

    assert numbers(release) == [3, 4]

    assert :ok = MissingTracks.unaccept(context.editor, release.id)
    assert MissingTracks.accepted(release.id) == []
  end
end
