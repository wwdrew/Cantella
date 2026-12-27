defmodule Cantella.Catalogue.DiscsTest do
  use Cantella.DataCase, async: true

  alias Cantella.Catalogue.{Artist, Discs, Recording, Release, Track}
  alias Cantella.Library.{AudioFile, StorageRoot}
  alias Cantella.{ExternalLink, Repo}

  # Def FX's Baptism: two discs in one folder; MusicBrainz lists both
  # numbers and the second disc's name, but not which number is which.
  defp baptism!(opts \\ []) do
    root = Repo.insert!(%StorageRoot{name: "Music", path: "/music"})
    artist = Repo.insert!(%Artist{name: "Def FX", name_key: "def fx"})

    release =
      Repo.insert!(%Release{
        title: "Baptism",
        grouping_key: "baptism",
        artist_id: artist.id,
        catalog_number: "PHCD-29X"
      })

    for {disc, count} <- [{1, 3}, {2, 2}], n <- 1..count do
      recording = Repo.insert!(%Recording{title: "Track #{disc}-#{n}"})

      track =
        Repo.insert!(%Track{
          release_id: release.id,
          recording_id: recording.id,
          title: "Track #{disc}-#{n}",
          disc_number: disc,
          track_number: n,
          position_key: "#{disc}-#{n}"
        })

      Repo.insert!(%AudioFile{
        storage_root_id: root.id,
        relative_path: "Def FX/Baptism (PHCD-29X)/0#{disc} 0#{n}.flac",
        format: :flac,
        codec: "flac",
        size: 1,
        mtime: ~U[2026-01-01 00:00:00Z],
        last_seen_at: DateTime.utc_now(),
        track_id: track.id,
        tags: Keyword.get(opts, :tags, %{}) |> Map.merge(%{"DISCNUMBER" => ["#{disc}"]})
      })
    end

    numbers = Keyword.get(opts, :numbers, ["PHCD-29", "PHCD-29X"])

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz",
      external_id: Ecto.UUID.generate(),
      name: "Baptism",
      status: :linked,
      origin: :tags,
      details: %{
        "facts" => %{
          "catalog_number" => hd(numbers),
          "catalog_numbers" => numbers,
          "discs" => [
            %{"position" => 1, "format" => "CD", "tracks" => 3},
            %{"position" => 2, "title" => "Live at Small Planet", "format" => "CD", "tracks" => 2}
          ]
        }
      }
    })

    release
  end

  test "suggests the numbers in order, takes the name from MusicBrainz, and flags it to check" do
    r = baptism!()
    %{discs: [one, two], verify?: true} = Discs.for_release(r.id)

    assert {one.number, one.catalog_number, one.catalog_source} == {1, "PHCD-29", :suggested}
    assert {two.number, two.catalog_number, two.catalog_source} == {2, "PHCD-29X", :suggested}
    assert {two.title, two.title_source} == {"Live at Small Planet", :musicbrainz}
    assert {one.tracks, one.expected, two.tracks, two.expected} == {3, 3, 2, 2}
  end

  test "does not guess when the order and the numbers' shape disagree" do
    r = baptism!(numbers: ["PHCD-29X", "PHCD-29"])
    %{discs: [one, two], verify?: false} = Discs.for_release(r.id)
    assert {one.catalog_number, two.catalog_number} == {nil, nil}
  end

  test "does not guess when there are not as many numbers as discs" do
    r = baptism!(numbers: ["PHCD-29"])
    assert %{verify?: false} = Discs.for_release(r.id)
  end

  test "reads numbers the discs' own tags hold" do
    r = baptism!()

    Repo.update_all(
      from(f in AudioFile, where: like(f.relative_path, "%/02 %")),
      set: [tags: %{"DISCNUMBER" => ["2"], "CATALOGNUMBER" => ["PHCD-29X"]}]
    )

    Repo.update_all(
      from(f in AudioFile, where: like(f.relative_path, "%/01 %")),
      set: [tags: %{"DISCNUMBER" => ["1"], "CATALOGNUMBER" => ["PHCD-29"]}]
    )

    %{discs: [one, two]} = Discs.for_release(r.id)
    assert {one.catalog_number, one.catalog_source} == {"PHCD-29", :tags}
    assert {two.catalog_number, two.catalog_source} == {"PHCD-29X", :tags}
  end

  test "confirming settles it, and the tags are planned per disc" do
    r = baptism!()
    scope = Cantella.AccountsFixtures.scope_fixture(:admin)

    assert :ok = Discs.confirm_shown(scope, r.id)
    assert %{verify?: false, discs: [%{catalog_source: :confirmed}, _]} = Discs.for_release(r.id)

    assert {:ok, _release, plan} = Discs.tag_plan(scope, r.id)
    # The test's folder isn't a real one, so Cantella won't write there; the
    # plan still says what it would do.
    entries = plan.files ++ plan.unwritable
    assert length(entries) == 5

    by_disc =
      Map.new(entries, fn e ->
        {e.file.relative_path |> Path.basename() |> String.slice(0, 2), e.fields}
      end)

    assert {_, "PHCD-29"} = by_disc["01"][:catalog_number]
    assert {_, "PHCD-29X"} = by_disc["02"][:catalog_number]
    assert {_, "Live at Small Planet"} = by_disc["02"][:discsubtitle]

    assert :ok = Discs.forget(scope, r.id)
    assert %{verify?: true} = Discs.for_release(r.id)
  end

  test "lists the releases whose numbers still need checking" do
    r = baptism!()
    assert Discs.unverified_release_ids() == [r.id]
    Discs.confirm_shown(Cantella.AccountsFixtures.scope_fixture(:admin), r.id)
    assert Discs.unverified_release_ids() == []
  end
end
