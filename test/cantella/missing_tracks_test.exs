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
