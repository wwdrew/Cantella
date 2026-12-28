defmodule CantellaWeb.Catalogue.MatchReviewLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.Editions.{Candidate, Search}
  alias Cantella.{Editions, ExternalLink, MusicBrainz, Repo}

  setup :log_in_editor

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

  defp link!(release, facts, opts \\ []) do
    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz",
      external_id: opts[:id] || Ecto.UUID.generate(),
      name: opts[:name] || release.title,
      status: :linked,
      origin: opts[:origin] || :tags,
      details: %{"facts" => facts}
    })
  end

  test "lists an album linked to a release with another catalogue number, and why",
       %{conn: conn} do
    churn = album!("Churn", "Shihad", catalog_number: "D30968")
    fine = album!("Killjoy", "Shihad", catalog_number: "WEA 1")

    link!(churn, %{"album_artist" => "Shihad", "catalog_number" => "N 0249-2"},
      name: "Churn (Germany)"
    )

    link!(fine, %{"album_artist" => "Shihad", "catalog_number" => "WEA 1"})

    {:ok, view, _} = live(conn, ~p"/releases/matches")

    assert has_element?(view, "#match-#{churn.id}", "Churn")
    # The link is your own tag's, and only the number differs: a tag to fix or
    # another pressing, never a wrong match.
    assert has_element?(view, "#level-#{churn.id}", "Warning")
    assert has_element?(view, "#reason-#{churn.id}-tags", "D30968")
    assert has_element?(view, "#reason-#{churn.id}-tags", "N 0249-2")
    assert has_element?(view, "#reason-#{churn.id}-tags", "another pressing")
    assert has_element?(view, "#match-#{churn.id}", "own MusicBrainz tag chose")
    refute has_element?(view, "#match-#{fine.id}")
  end

  test "a link Cantella chose itself, with another catalogue number, is still a bad match",
       %{conn: conn} do
    r = album!("Churn", "Shihad", catalog_number: "D30968")
    link!(r, %{"album_artist" => "Shihad", "catalog_number" => "N 0249-2"}, origin: :matched)

    {:ok, view, _} = live(conn, ~p"/releases/matches")

    assert has_element?(view, "#level-#{r.id}", "Wrong")
    assert has_element?(view, "#reason-#{r.id}-catalog_number", "N 0249-2")
  end

  test "another catalogue number alongside other differences is still a bad match",
       %{conn: conn} do
    r = album!("Churn", "Shihad", catalog_number: "D30968", barcode: "111")

    link!(r, %{
      "album_artist" => "Shihad",
      "catalog_number" => "N 0249-2",
      "barcode" => "222"
    })

    {:ok, view, _} = live(conn, ~p"/releases/matches")

    assert has_element?(view, "#level-#{r.id}", "Wrong")
    assert has_element?(view, "#reason-#{r.id}-catalog_number")
    assert has_element?(view, "#reason-#{r.id}-barcode")
  end

  test "the right release with a different catalogue number is a tag to fix, not a bad match",
       %{conn: conn} do
    r =
      album!("Remedy", "Basement Jaxx", catalog_number: "XLCD 129", barcode: "5021456097043")

    link!(r, %{
      "album_artist" => "Basement Jaxx",
      "catalog_number" => "ADDCD053",
      "barcode" => "5021456097043"
    })

    {:ok, view, _} = live(conn, ~p"/releases/matches")

    assert has_element?(view, "#reason-#{r.id}-tags", "barcode matches")
    assert has_element?(view, "#reason-#{r.id}-tags", "ADDCD053")
    assert has_element?(view, "#tags-#{r.id}", "only a detail differs")
    refute has_element?(view, "#look-#{r.id}")
    refute has_element?(view, "#look-all")
  end

  test "a number Discogs confirms, or MusicBrainz gives without its prefix, is a warning to acknowledge",
       %{conn: conn} do
    r = album!("Surgical Remission / Surplus Steel", "Carcass", catalog_number: "NB 3443-0")
    link = link!(r, %{"album_artist" => "Carcass", "catalog_number" => "3443-0"})

    other = album!("Heartwork", "Carcass", catalog_number: "CDVUS 32")
    link!(other, %{"album_artist" => "Carcass", "catalog_number" => "CDVUS 99"})

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: other.id,
      source: "discogs",
      external_id: "1",
      status: :linked,
      origin: :confirmed,
      details: %{"facts" => %{"catalog_number" => "CDVUS 32"}}
    })

    {:ok, view, _} = live(conn, ~p"/releases/matches")

    assert has_element?(view, "#level-#{r.id}", "Warning")
    assert has_element?(view, "#reason-#{r.id}-number_confirmed", "without its prefix")
    assert has_element?(view, "#reason-#{other.id}-number_confirmed", "Discogs gives CDVUS 32")
    refute has_element?(view, "#look-#{r.id}")

    # Acknowledged, it goes; something worse that turns up later would not.
    view |> element("#fine-#{r.id}") |> render_click()
    refute has_element?(view, "#match-#{r.id}")

    link = Repo.get!(ExternalLink, link.id)

    link
    |> Ecto.Changeset.change(
      details:
        Map.put(link.details, "facts", %{
          "album_artist" => "Someone Else",
          "catalog_number" => "3443-0"
        })
    )
    |> Repo.update!()

    {:ok, view, _} = live(conn, ~p"/releases/matches")
    assert has_element?(view, "#level-#{r.id}", "Wrong match?")
    refute has_element?(view, "#reason-#{r.id}-number_confirmed")
  end

  test "flags one MusicBrainz release linked to two albums", %{conn: conn} do
    id = Ecto.UUID.generate()
    one = album!("The Wall", "Pink Floyd")
    two = album!("Animals", "Pink Floyd")
    link!(one, %{"album_artist" => "Pink Floyd"}, id: id)
    link!(two, %{"album_artist" => "Pink Floyd"}, id: id)

    {:ok, view, _} = live(conn, ~p"/releases/matches")

    assert has_element?(view, "#reason-#{one.id}-shared", "Animals")
    assert has_element?(view, "#reason-#{two.id}-shared", "The Wall")
  end

  test "an album artist that is another name for the same artist is not flagged",
       %{conn: conn} do
    r = album!("Pacifier", "Shihad")
    link!(r, %{"album_artist" => "Pacifier"})

    {:ok, view, _} = live(conn, ~p"/releases/matches")
    assert has_element?(view, "#reason-#{r.id}-artist")

    artist = Repo.get!(Artist, r.artist_id)

    Repo.insert!(%Cantella.ArtistProfiles.Profile{
      artist_id: artist.id,
      checked_at: DateTime.utc_now(:second),
      facts: %{"aliases" => ["Pacifier"]}
    })

    {:ok, view, _} = live(conn, ~p"/releases/matches")
    refute has_element?(view, "#match-#{r.id}")
  end

  test "a better match is offered, switched with a confirm, and put back", %{conn: conn} do
    r = album!("Churn", "Shihad", catalog_number: "D30968")
    old = link!(r, %{"album_artist" => "Shihad", "catalog_number" => "N 0249-2"}, name: "Germany")

    old
    |> Ecto.Changeset.change(details: Map.put(old.details, "reviewed_at", "2026-12-24T00:00:00Z"))
    |> Repo.update!()

    search = Repo.insert!(%Search{release_id: r.id, source: "musicbrainz", outcome: :linked})
    better_id = Ecto.UUID.generate()

    candidate =
      Repo.insert!(%Candidate{
        search_id: search.id,
        external_id: better_id,
        title: "Churn (New Zealand)",
        catnos: ["D30968"],
        agrees: ["catalog_number", "disc_id"],
        disagrees: [],
        position: 0
      })

    assert Editions.score(candidate) > 80

    {:ok, view, _} = live(conn, ~p"/releases/matches")

    assert has_element?(view, "#better-#{candidate.id}", "Churn (New Zealand)")

    view |> element("#ask-switch-#{candidate.id}") |> render_click()
    assert has_element?(view, "#confirm-#{candidate.id}", "aren't changed")
    assert %{external_id: same} = MusicBrainz.linked("release", r.id)
    assert same == old.external_id

    view |> element("#switch-#{candidate.id}") |> render_click()
    assert %{external_id: ^better_id} = MusicBrainz.linked("release", r.id)
    assert has_element?(view, "#put-back-#{old.id}")

    view |> element("#put-back-#{old.id}") |> render_click()
    assert %{external_id: back} = MusicBrainz.linked("release", r.id)
    assert back == old.external_id
    refute has_element?(view, "#put-back-#{old.id}")
  end

  test "a pasted MusicBrainz link replaces the match, and can be put back", %{conn: conn} do
    r = album!("Remedy", "Basement Jaxx", catalog_number: "XLCD 129")

    old =
      link!(r, %{"album_artist" => "Basement Jaxx", "catalog_number" => "XL 1"}, name: "Other")

    right = Ecto.UUID.generate()

    {:ok, view, _} = live(conn, ~p"/releases/matches")

    view
    |> form("#link-form-#{r.id}", %{"url" => "not a link"})
    |> render_submit()

    assert has_element?(view, "#flash-error", "isn't a MusicBrainz release link")
    assert %{external_id: same} = MusicBrainz.linked("release", r.id)
    assert same == old.external_id

    view
    |> form("#link-form-#{r.id}", %{"url" => "https://musicbrainz.org/release/#{right}"})
    |> render_submit()

    assert %{external_id: ^right} = MusicBrainz.linked("release", r.id)
    assert has_element?(view, "#put-back-#{old.id}")

    # The files still name the old release; writing the new ID is offered, after a look.
    view |> element("#id-preview-#{old.id}") |> render_click()
    assert has_element?(view, "#id-confirm-#{old.id}", "already carry this ID")
    refute has_element?(view, "#id-write-#{old.id}")

    view |> element("#put-back-#{old.id}") |> render_click()
    assert %{external_id: back} = MusicBrainz.linked("release", r.id)
    assert back == old.external_id
  end

  test "This is fine takes an album off the list", %{conn: conn} do
    r = album!("Churn", "Shihad", catalog_number: "D30968")
    link = link!(r, %{"album_artist" => "Shihad", "catalog_number" => "N 0249-2"})

    {:ok, view, _} = live(conn, ~p"/releases/matches")
    view |> element("#fine-#{r.id}") |> render_click()

    refute has_element?(view, "#match-#{r.id}")
    assert %ExternalLink{status: :linked} = Repo.get!(ExternalLink, link.id)
  end

  test "looking for a better match keeps the finds beside the link and links nothing",
       %{conn: conn} do
    r = album!("Churn", "Shihad", catalog_number: "D30968")
    old = link!(r, %{"album_artist" => "Shihad", "catalog_number" => "N 0249-2"})
    better_id = Ecto.UUID.generate()

    found = fn id, title, catno ->
      %{
        external_id: id,
        title: title,
        year: nil,
        country: nil,
        formats: ["CD"],
        labels: [],
        catnos: [catno],
        barcodes: [],
        tracks: nil,
        thumb: nil,
        tracklist: []
      }
    end

    find = fn _release, _ours ->
      {:ok,
       [
         found.(old.external_id, "Germany", "N 0249-2"),
         found.(better_id, "New Zealand", "D30968")
       ]}
    end

    assert :ok = Editions.review("musicbrainz", r.id, find)

    assert %{external_id: same} = MusicBrainz.linked("release", r.id)
    assert same == old.external_id

    {:ok, view, _} = live(conn, ~p"/releases/matches")
    assert has_element?(view, "#match-#{r.id}", "New Zealand")
    refute has_element?(view, "#match-#{r.id}", "Germany)")
  end

  test "ripped discs rule out vinyl and cassette editions, and a catalogue number counts heavily" do
    ours = %{
      title: "T",
      artist: "A",
      ripped: true,
      barcode: nil,
      catalog_number: "AB 1",
      label: nil,
      country: nil,
      media: nil,
      year: nil,
      tracks: 10,
      tracklist: []
    }

    vinyl = %{
      barcodes: [],
      catnos: [],
      labels: [],
      country: nil,
      formats: ["12\" Vinyl"],
      year: nil,
      tracks: 10
    }

    assert "ripped" in Editions.compare(vinyl, ours).disagrees

    other = %{vinyl | formats: ["CD"], catnos: ["ZZ 9"]}
    same = %{vinyl | formats: ["CD"], catnos: ["AB 1"]}

    assert Editions.score(Editions.compare(other, ours)) < 30
    assert Editions.score(Editions.compare(same, ours)) > 60
  end

  test "albums of a box set linked to the box's own release are not flagged", %{conn: conn} do
    box =
      Repo.insert!(%Cantella.BoxSets.BoxSet{
        name: "Oh By The Way",
        catalog_number: "511 2672",
        folder: "Pink Floyd/Oh By The Way"
      })

    id = Ecto.UUID.generate()
    one = album!("The Wall", "Pink Floyd", catalog_number: "511 2672", box_set_id: box.id)
    two = album!("Animals", "Pink Floyd", catalog_number: "511 2672", box_set_id: box.id)

    facts = %{
      "album_artist" => "Pink Floyd",
      "catalog_number" => ["50999 511267 2 8", "511.2672"],
      "tracks" => List.duplicate("t", 148)
    }

    link!(one, facts, id: id, origin: :matched)
    link!(two, facts, id: id, origin: :matched)

    {:ok, view, _} = live(conn, ~p"/releases/matches")

    refute has_element?(view, "#match-#{one.id}")
    refute has_element?(view, "#match-#{two.id}")
  end

  test "an album of a box set linked to some other release is still flagged", %{conn: conn} do
    box =
      Repo.insert!(%Cantella.BoxSets.BoxSet{
        name: "Oh By The Way",
        catalog_number: "511 2672",
        folder: "Pink Floyd/Oh By The Way"
      })

    one = album!("Piper", "Pink Floyd", catalog_number: "511 2672", box_set_id: box.id)

    link!(one, %{"album_artist" => "Pink Floyd", "catalog_number" => ["CDP 1"]}, origin: :matched)

    {:ok, view, _} = live(conn, ~p"/releases/matches")
    assert has_element?(view, "#match-#{one.id}")
  end

  test "a box set matched to the album's MusicBrainz release explains the album's link", %{
    conn: conn
  } do
    id = Ecto.UUID.generate()

    box =
      Repo.insert!(%Cantella.BoxSets.BoxSet{
        name: "Oh By The Way",
        folder: "Pink Floyd/Oh By The Way",
        source: "musicbrainz",
        external_id: id
      })

    one = album!("The Wall", "Pink Floyd", catalog_number: "511 2672", box_set_id: box.id)
    link!(one, %{"album_artist" => "Pink Floyd", "catalog_number" => "50999 511267 2 8"}, id: id)

    {:ok, view, _} = live(conn, ~p"/releases/matches")
    refute has_element?(view, "#match-#{one.id}")
  end

  test "a release with a catalogue number for each disc matches either", %{conn: conn} do
    r = album!("Baptism", "Skinny Puppy", catalog_number: "PHCD-29X")

    link!(r, %{
      "album_artist" => "Skinny Puppy",
      "catalog_number" => "PHCD-29",
      "catalog_numbers" => ["PHCD-29", "PHCD-29X"]
    })

    {:ok, view, _} = live(conn, ~p"/releases/matches")
    refute has_element?(view, "#match-#{r.id}")
  end
end
