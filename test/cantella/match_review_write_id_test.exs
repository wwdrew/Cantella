defmodule Cantella.MatchReviewWriteIdTest do
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{ExternalLink, Library, MatchReview, Repo}
  alias Cantella.Catalogue.Release
  alias Cantella.Media.Mutagen

  @moduletag :tmp_dir

  test "after a switch, the new release's ID is previewed, then written to the files",
       %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})
    old = Ecto.UUID.generate()
    new = Ecto.UUID.generate()

    for n <- 1..2 do
      audio_file!(Path.join([dir, "Basement Jaxx", "Remedy", "0#{n}.flac"]),
        tags: %{
          artist: "Basement Jaxx",
          album: "Remedy",
          title: "Track #{n}",
          track: n,
          MUSICBRAINZ_ALBUMID: old
        },
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    for queue <- [:scans, :inspect, :catalogue], do: Oban.drain_queue(queue: queue)
    assert [release] = Repo.all(Release)

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz",
      external_id: old,
      name: "Remedy (AU)",
      status: :linked,
      origin: :tags
    })

    {:ok, _} =
      MatchReview.switch_to_link(admin, release.id, "https://musicbrainz.org/release/#{new}")

    assert {:ok, %{id: ^new, files: 2, unwritable: 0}} = MatchReview.id_preview(admin, release.id)

    # Looking changed nothing.
    {:ok, %{tags: before}} = Mutagen.read(Path.join([dir, "Basement Jaxx", "Remedy", "01.flac"]))
    assert List.wrap(before["MUSICBRAINZ_ALBUMID"] || before["musicbrainz_albumid"]) == [old]

    assert {:ok, _change} = MatchReview.write_id(admin, release.id)
    Oban.drain_queue(queue: :tags)

    for file <- ["01.flac", "02.flac"] do
      {:ok, %{tags: tags}} = Mutagen.read(Path.join([dir, "Basement Jaxx", "Remedy", file]))
      assert List.wrap(tags["MUSICBRAINZ_ALBUMID"] || tags["musicbrainz_albumid"]) == [new]
    end

    assert {:ok, %{files: 0}} = MatchReview.id_preview(admin, release.id)
    assert {:error, :nothing_to_write} = MatchReview.write_id(admin, release.id)
  end
end
