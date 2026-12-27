defmodule Cantella.NamingBoxTest do
  use Cantella.DataCase, async: true

  alias Cantella.{ExternalLink, Naming, Repo}
  alias Cantella.BoxSets.BoxSet
  alias Cantella.Catalogue.{Artist, Release, Track}
  alias Cantella.Library.AudioFile

  defp album!(title, attrs) do
    a =
      Repo.get_by(Artist, name_key: "pink floyd") ||
        Repo.insert!(%Artist{name: "Pink Floyd", name_key: "pink floyd"})

    Repo.insert!(
      struct(%Release{title: title, grouping_key: String.downcase(title), artist_id: a.id}, attrs)
    )
  end

  defp link!(release, external_id, facts) do
    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz",
      external_id: external_id,
      name: release.title,
      status: :linked,
      origin: :tags,
      details: %{"facts" => facts}
    })
  end

  defp folder_number(release) do
    release = Naming.prepare(Repo.preload(%{release | tracks: []}, :artist))
    track = %Track{title: "x", track_number: 1, disc_number: 1, artist: release.artist}

    file = %AudioFile{
      id: Ecto.UUID.generate(),
      relative_path: "old/x.flac",
      bitrate: 1_000_000,
      duration_ms: 125_000
    }

    Naming.variables(release, track, file)["catalognumber"]
  end

  setup do
    box =
      Repo.insert!(%BoxSet{
        name: "Oh By The Way",
        catalog_number: "511 2672",
        folder: "Pink Floyd/Oh By The Way (511 2672)",
        source: "musicbrainz",
        external_id: "box-release"
      })

    %{box: box}
  end

  test "an album in a box is named by its own release's number, not the box's", %{box: box} do
    piper = album!("Piper", catalog_number: "511 2672", box_set_id: box.id)
    link!(piper, "piper-release", %{"catalog_number" => "50999 503923 22"})

    assert folder_number(piper) == "50999 503923 22"
  end

  test "an album in a box with no number of its own is named without one", %{box: box} do
    wall = album!("The Wall", catalog_number: "511 2672", box_set_id: box.id)
    link!(wall, "box-release", %{"catalog_number" => "50999 511267 2 8"})

    assert folder_number(wall) == nil
  end

  test "an album that already has its own number keeps it, and one outside a box is untouched",
       %{box: box} do
    own = album!("Animals", catalog_number: "CDP 1", box_set_id: box.id)
    free = album!("Meddle", catalog_number: "511 2672")

    assert folder_number(own) == "CDP 1"
    assert folder_number(free) == "511 2672"
  end

  test "a confirmed number wins, and confirmed as none means none", %{box: box} do
    piper = album!("Piper", catalog_number: "511 2672", box_set_id: box.id)
    wall = album!("The Wall", catalog_number: "511 2672", box_set_id: box.id)
    link!(piper, "piper-release", %{"catalog_number" => "50999 503923 22"})
    editor = Cantella.AccountsFixtures.scope_fixture(:editor)

    :ok = Cantella.BoxSets.Numbers.confirm(editor, box, %{piper.id => "SHVL 1", wall.id => ""})

    assert folder_number(piper) == "SHVL 1"
    assert folder_number(wall) == nil
    assert [] = Cantella.BoxSets.Numbers.unconfirmed_release_ids()
  end

  test "an album is suggested the number of its own release, never the box's", %{box: box} do
    piper = album!("Piper", catalog_number: "511 2672", box_set_id: box.id)
    wall = album!("The Wall", catalog_number: "511 2672", box_set_id: box.id)
    link!(piper, "piper-release", %{"catalog_number" => "50999 503923 22"})
    link!(wall, "box-release", %{"catalog_number" => "50999 511267 2 8"})

    assert [
             %{release: %{title: "Piper"}, number: "50999 503923 22", source: :musicbrainz},
             %{release: %{title: "The Wall"}, number: nil, source: nil}
           ] = box |> Cantella.BoxSets.Numbers.for_box() |> Enum.sort_by(& &1.release.title)
  end

  test "a number that holds the box's, or is held by it, is the box's", %{box: box} do
    box = box |> Ecto.Changeset.change(catalog_number: "50999 511267 2 8") |> Repo.update!()
    wall = album!("The Wall", catalog_number: "511 2672", box_set_id: box.id)

    assert [%{number: nil, source: nil}] = Cantella.BoxSets.Numbers.for_box(box)
    assert folder_number(wall) == nil
    assert Cantella.BoxSets.Numbers.box_number?("511 2672", "50999 511267 2 8")
    refute Cantella.BoxSets.Numbers.box_number?("CDP 1", "50999 511267 2 8")
  end
end
