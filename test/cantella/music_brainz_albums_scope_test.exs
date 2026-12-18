defmodule Cantella.MusicBrainz.AlbumsScopeTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures

  alias Cantella.Catalogue.Release
  alias Cantella.{ExternalLink, MusicBrainz, Repo}

  setup do
    release =
      Repo.insert!(%Release{title: "Animal", grouping_key: "animal-#{System.unique_integer()}"})

    link =
      Repo.insert!(%ExternalLink{
        subject_type: "release",
        subject_id: release.id,
        source: "musicbrainz_album",
        external_id: "g1",
        name: "Animal",
        status: :linked,
        origin: :matched,
        details: %{"facts" => %{"album" => "Animal", "release_group_mbid" => "g1"}}
      })

    %{release: release, link: link}
  end

  test "only an Editor can unlink an album", %{release: release} do
    assert {:error, :unauthorized} = MusicBrainz.Albums.unlink(scope_fixture(:viewer), release.id)
    assert MusicBrainz.Albums.linked(release.id)

    assert :ok = MusicBrainz.Albums.unlink(scope_fixture(:editor), release.id)
    assert MusicBrainz.Albums.linked(release.id) == nil
  end

  test "only an Editor can keep an album", %{release: release, link: link} do
    MusicBrainz.Albums.unlink(scope_fixture(:editor), release.id)

    assert {:error, :unauthorized} =
             MusicBrainz.Albums.keep_album(scope_fixture(:viewer), link, release.id)

    assert MusicBrainz.Albums.linked(release.id) == nil

    assert :ok = MusicBrainz.Albums.keep_album(scope_fixture(:editor), link, release.id)
    assert %{external_id: "g1"} = MusicBrainz.Albums.linked(release.id)
  end
end
