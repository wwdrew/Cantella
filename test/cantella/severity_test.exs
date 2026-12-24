defmodule Cantella.SeverityTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures

  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.Severity.Releases
  alias Cantella.{ExternalLink, Repo, Severity}

  defp album!(title, artist, attrs \\ []) do
    a =
      Repo.get_by(Artist, name_key: String.downcase(artist)) ||
        Repo.insert!(%Artist{name: artist, name_key: String.downcase(artist)})

    Repo.insert!(
      struct(
        %Release{title: title, grouping_key: String.downcase(title), artist_id: a.id},
        attrs
      )
    )
  end

  defp link!(release, facts) do
    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz",
      external_id: Ecto.UUID.generate(),
      name: release.title,
      status: :linked,
      origin: :tags,
      details: %{"facts" => facts}
    })
  end

  describe "levels and the border" do
    test "worst first, and a border only when there is a detail or more to do" do
      assert Severity.levels() == [:wrong, :differs, :note]
      assert Severity.worst([:note, :wrong, :differs]) == :wrong
      assert Severity.ring(nil) == nil
      assert Severity.ring(%{level: :note, work: 1.0}) == nil
      assert Severity.ring(%{level: :differs, work: 1.5}) =~ "hsl(39"
      assert Severity.ring(%{level: :wrong, work: 6.0}) =~ "hsl(0 "
    end

    test "more work is redder" do
      hue = fn work ->
        [_, h] = Regex.run(~r/hsl\((\d+) /, Severity.ring(%{level: :wrong, work: work}))
        String.to_integer(h)
      end

      assert hue.(1.5) > hue.(3.0)
      assert hue.(3.0) > hue.(6.0)
    end

    test "every Needs you row has a level, and connections failing are wrong" do
      assert Severity.of_id("attention-musicbrainz-failing") == :wrong
      assert Severity.of_id("attention-missing-tracks") == :differs
      assert Severity.of_id("attention-discogs-candidates") == :note
      assert Severity.of_id("attention-upgraded-abc") == :note
    end

    test "a suggested change to what an album is outranks wording" do
      assert Severity.field_level(:album_artist) == :wrong
      assert Severity.field_level(:catalog_number) == :differs
      assert Severity.field_level(:genre) == :note
    end
  end

  describe "an album's state" do
    setup do
      %{scope: scope_fixture(:admin)}
    end

    test "a wrong match is wrong; a right match with a differing number is a detail", %{
      scope: scope
    } do
      wrong = album!("Churn", "Shihad", catalog_number: "D30968")
      link!(wrong, %{"album_artist" => "Shihad", "catalog_number" => "N 0249-2"})

      differs =
        album!("Remedy", "Basement Jaxx", catalog_number: "XLCD 129", barcode: "5021456097043")

      link!(differs, %{
        "album_artist" => "Basement Jaxx",
        "catalog_number" => "ADDCD053",
        "barcode" => "5021456097043"
      })

      states = Releases.states(scope)

      assert %{level: :wrong, reasons: reasons} = states[wrong.id]
      assert Enum.any?(reasons, &(&1.kind == :match_wrong))
      assert states[differs.id].level == :differs
      assert states[wrong.id].work > states[differs.id].work
    end

    test "a missing genre is only a note", %{scope: scope} do
      bare = album!("Bare", "Nobody")
      state = Releases.states(scope)[bare.id]

      assert %{level: :note} = Enum.find(state.reasons, &(&1.kind == :no_genre))
      assert state.level != :wrong
      assert Severity.ring(%{level: :note, work: 1.0}) == nil
    end

    test "a detail can be acknowledged and stays quiet; a wrong one can't be", %{scope: scope} do
      differs =
        album!("Remedy", "Basement Jaxx", catalog_number: "XLCD 129", barcode: "5021456097043")

      link!(differs, %{
        "album_artist" => "Basement Jaxx",
        "catalog_number" => "ADDCD053",
        "barcode" => "5021456097043"
      })

      wrong = album!("Churn", "Shihad", catalog_number: "D30968")
      link!(wrong, %{"album_artist" => "Shihad", "catalog_number" => "N 0249-2"})

      assert :ok = Releases.acknowledge(scope, differs.id, :match_differs)

      refute Enum.any?(
               Releases.states(scope)[differs.id].reasons,
               &(&1.kind == :match_differs)
             )

      assert {:error, :cannot_acknowledge} = Releases.acknowledge(scope, wrong.id, :match_wrong)
      assert Enum.any?(Releases.states(scope)[wrong.id].reasons, &(&1.kind == :match_wrong))

      assert ["match_differs"] = Releases.acknowledged(differs.id)
      :ok = Releases.unacknowledge(scope, differs.id, "match_differs")
      assert Enum.any?(Releases.states(scope)[differs.id].reasons, &(&1.kind == :match_differs))
    end

    test "a viewer can't acknowledge" do
      viewer = scope_fixture(:viewer)
      r = album!("Remedy", "Basement Jaxx")
      assert {:error, :unauthorized} = Releases.acknowledge(viewer, r.id, :no_genre)
    end

    test "an artist shows their worst album and the work across them", %{scope: scope} do
      one = album!("Churn", "Shihad", catalog_number: "D30968")
      link!(one, %{"album_artist" => "Shihad", "catalog_number" => "N 0249-2"})
      two = album!("Killjoy", "Shihad")

      artists = Releases.artists(scope)
      artist_id = one.artist_id

      assert %{level: :wrong, work: work} = artists[artist_id]
      assert work >= Releases.states(scope)[one.id].work / 2
      assert two.artist_id == artist_id
    end
  end
end
