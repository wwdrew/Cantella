defmodule Cantella.Catalogue.ArtistMergeTest do
  use Cantella.DataCase, async: true

  import Ecto.Query
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.Library
  alias Cantella.Repo
  alias Cantella.Catalogue.{Artist, ArtistMerge, Release}

  defp artist!(attrs),
    do: Repo.insert!(struct(Artist, Map.merge(%{name: "Shihad", name_key: "shihad"}, attrs)))

  defp release!(artist, title),
    do:
      Repo.insert!(%Release{
        title: title,
        artist_id: artist.id,
        grouping_key: "tags:shihad|#{title}|#{System.unique_integer([:positive])}"
      })

  test "one Artist's releases all end up on the other, which keeps its ID" do
    linked = artist!(%{musicbrainz_id: Ecto.UUID.generate(), sort_name: "Shihad"})
    plain = artist!(%{})
    release!(linked, "Old Gods")
    release!(plain, "Killjoy")

    ArtistMerge.merge!(linked.id, plain.id)

    assert Repo.get(Artist, plain.id) == nil
    assert Repo.get!(Artist, linked.id).musicbrainz_id == linked.musicbrainz_id

    assert Repo.all(from r in Release, where: r.artist_id == ^linked.id, select: r.title)
           |> Enum.sort() == ["Killjoy", "Old Gods"]
  end

  test "a split decision about the dropped Artist's name carries over, members and all" do
    linked = artist!(%{musicbrainz_id: Ecto.UUID.generate()})
    plain = artist!(%{})
    other = artist!(%{name: "Someone", name_key: "someone"})

    Repo.insert!(%Cantella.Catalogue.ArtistSplit{
      artist_id: plain.id,
      status: :split,
      source: "tags",
      parts: ["Shihad", "Someone"]
    })

    Repo.insert!(%Cantella.Catalogue.ArtistSplitMember{
      split_id: plain.id,
      member_id: other.id,
      position: 1
    })

    ArtistMerge.merge!(linked.id, plain.id)

    assert %{status: :split} = Repo.get!(Cantella.Catalogue.ArtistSplit, linked.id)

    assert [other.id] ==
             Repo.all(
               from m in Cantella.Catalogue.ArtistSplitMember,
                 where: m.split_id == ^linked.id,
                 select: m.member_id
             )
  end

  test "finds same-named Artists, the one with a MusicBrainz ID first" do
    plain = artist!(%{})
    linked = artist!(%{musicbrainz_id: Ecto.UUID.generate()})
    artist!(%{name: "Tool", name_key: "tool"})

    assert [[first, second]] = ArtistMerge.duplicates()
    assert first.id == linked.id
    assert second.id == plain.id
  end

  test "a leading The doesn't hide a duplicate" do
    linked =
      artist!(%{
        name: "The Dandy Warhols",
        name_key: "the dandy warhols",
        musicbrainz_id: Ecto.UUID.generate()
      })

    plain = artist!(%{name: "Dandy Warhols", name_key: "dandy warhols"})

    assert [[first, second]] = ArtistMerge.duplicates()
    assert {first.id, second.id} == {linked.id, plain.id}
    assert [%{key: "dandy warhols"}] = ArtistMerge.review()
    assert {:ok, found} = ArtistMerge.find_other("the DANDY warhols", plain)
    assert found.id == linked.id
    assert :error = ArtistMerge.find_other("Nobody Here", plain)
  end

  test "two Artists MusicBrainz knows by different IDs are never merged by hand" do
    admin = scope_fixture(:admin)
    one = artist!(%{name: "A", name_key: "a", musicbrainz_id: Ecto.UUID.generate()})
    two = artist!(%{name: "B", name_key: "b", musicbrainz_id: Ecto.UUID.generate()})

    assert {:error, :different_people} = ArtistMerge.merge(admin, one.id, two.id)
    assert Repo.get(Artist, two.id)
  end

  @moduletag :tmp_dir

  test "cataloguing a file with a MusicBrainz ID folds in a same-named Artist without one",
       %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    plain = artist!(%{})
    linked = artist!(%{musicbrainz_id: Ecto.UUID.generate()})
    release!(plain, "Killjoy")
    plain_id = plain.id

    audio_file!(Path.join([dir, "Shihad", "Old Gods", "01.flac"]),
      tags: %{
        "artist" => "Shihad",
        "album_artist" => "Shihad",
        "album" => "Old Gods",
        "title" => "Tear Down Those Names",
        "track" => "1",
        "date" => "2021",
        "MUSICBRAINZ_ARTISTID" => linked.musicbrainz_id,
        "MUSICBRAINZ_ALBUMARTISTID" => linked.musicbrainz_id
      },
      seconds: 0.1
    )

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    assert [only] = Repo.all(from a in Artist, where: a.name_key == "shihad")
    assert only.id == linked.id

    assert Repo.get(Artist, plain_id) == nil

    assert "Old Gods" in Repo.all(
             from r in Release, where: r.artist_id == ^linked.id, select: r.title
           )
  end

  test "only an Editor can merge a group or mark it as different people" do
    linked = artist!(%{musicbrainz_id: Ecto.UUID.generate()})
    plain = artist!(%{})

    viewer = scope_fixture(:viewer)
    editor = scope_fixture(:editor)

    assert {:error, :unauthorized} = ArtistMerge.merge_group(viewer, "shihad", linked.id)
    assert {:error, :unauthorized} = ArtistMerge.not_duplicates(viewer, "shihad")
    assert Repo.get(Artist, plain.id)

    assert :ok = ArtistMerge.merge_group(editor, "shihad", linked.id)
    refute Repo.get(Artist, plain.id)
  end
end
