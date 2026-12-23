defmodule CantellaWeb.Catalogue.LinkConflictsLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.{ExternalLink, MusicBrainz, Repo}

  setup :log_in_editor

  defp album!(title, artist) do
    a = Repo.insert!(%Artist{name: artist, name_key: String.downcase(artist)})

    Repo.insert!(%Release{
      title: title,
      grouping_key: String.downcase(title),
      artist_id: a.id
    })
  end

  defp link!(release, status, external_id, name) do
    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz",
      external_id: external_id,
      name: name,
      status: status,
      origin: :tags
    })
  end

  test "lists every conflicting album, not just the first, and settles them in place",
       %{conn: conn} do
    one = album!("Blackjazz", "Shining")
    two = album!("Spawn", "Pyrrhon")
    for r <- [one, two], do: link!(r, :linked, Ecto.UUID.generate(), "Linked #{r.title}")
    c1 = link!(one, :conflict, Ecto.UUID.generate(), "Tags #{one.title}")
    c2 = link!(two, :conflict, Ecto.UUID.generate(), "Tags #{two.title}")

    {:ok, view, _} = live(conn, ~p"/releases/conflicts/musicbrainz")

    assert has_element?(view, "#conflict-#{c1.id}", "Blackjazz")
    assert has_element?(view, "#conflict-#{c2.id}", "Spawn")

    view |> element("#conflict-#{c1.id}-keep") |> render_click()

    refute has_element?(view, "#conflict-#{c1.id}")
    assert has_element?(view, "#conflict-#{c2.id}")

    view |> element("#conflict-#{c2.id}-use") |> render_click()

    assert has_element?(view, "#conflicts-empty")
    assert %ExternalLink{external_id: id} = MusicBrainz.linked("release", two.id)
    assert id == c2.external_id
  end

  test "shows what's wrong: your details beside both releases, and which fits better",
       %{conn: conn} do
    r = album!("Blackjazz", "Shining")
    r = r |> Ecto.Changeset.change(year: 2010, label: "Indie Recordings") |> Repo.update!()

    linked = link!(r, :linked, Ecto.UUID.generate(), "Blackjazz (reissue)")

    linked
    |> Ecto.Changeset.change(
      details: %{
        "facts" => %{
          "album" => "Blackjazz",
          "album_artist" => "Shining",
          "date" => "2015",
          "label" => "Other"
        }
      }
    )
    |> Repo.update!()

    c =
      link!(r, :conflict, Ecto.UUID.generate(), "Blackjazz")
      |> Ecto.Changeset.change(
        details: %{
          "facts" => %{
            "album" => "Blackjazz",
            "album_artist" => "Shining",
            "date" => "2010-01-18",
            "label" => "Indie Recordings"
          }
        }
      )
      |> Repo.update!()

    {:ok, view, html} = live(conn, ~p"/releases/conflicts/musicbrainz")

    assert html =~ "fits your files better"
    assert has_element?(view, "#conflict-#{c.id}-detail-wrong", "linked to")
    assert has_element?(view, "#conflict-#{c.id}-detail-wrong", "two editions")
    assert has_element?(view, "#conflict-#{c.id}-detail-options", "Suggested")
    assert has_element?(view, "#conflict-#{c.id}-detail-table", "Indie Recordings")
    assert has_element?(view, "#conflict-#{c.id}-detail-table", "2015")
    assert has_element?(view, "#conflict-#{c.id}-use.btn-primary")
    refute has_element?(view, "#conflict-#{c.id}-keep.btn-primary")
  end

  test "two releases with one title are told apart by their details", %{conn: conn} do
    r = album!("Contraband", "Veruca Salt")

    linked = link!(r, :linked, Ecto.UUID.generate(), "Contraband")

    linked
    |> Ecto.Changeset.change(
      details: %{
        "facts" => %{
          "media" => "Digital Media",
          "date" => "2013",
          "country" => "XW",
          "tracks" => [%{"disc" => 1, "number" => 1}, %{"disc" => 1, "number" => 2}]
        }
      }
    )
    |> Repo.update!()

    c =
      link!(r, :conflict, Ecto.UUID.generate(), "Contraband")
      |> Ecto.Changeset.change(
        details: %{
          "facts" => %{
            "media" => "CD",
            "date" => "2004",
            "country" => "US",
            "label" => "Rykodisc",
            "catalog_number" => "RCD 10001",
            "barcode" => "014431000123"
          }
        }
      )
      |> Repo.update!()

    {:ok, view, _} = live(conn, ~p"/releases/conflicts/musicbrainz")

    wrong = "#conflict-#{c.id}-detail-wrong"

    assert has_element?(
             view,
             wrong,
             "“Contraband” (CD, 2004, US, Rykodisc RCD 10001, barcode 014431000123)"
           )

    assert has_element?(view, wrong, "“Contraband” (Digital Media, 2013, XW, 2 tracks)")
  end

  test "an artist conflict says whose names they are and what each choice does", %{conn: conn} do
    a = Repo.insert!(%Artist{name: "Foe", name_key: "foe"})

    mk = fn status, name, profile ->
      Repo.insert!(%ExternalLink{
        subject_type: "artist",
        subject_id: a.id,
        source: "musicbrainz",
        external_id: Ecto.UUID.generate(),
        name: name,
        status: status,
        origin: :tags,
        details: %{"profile" => profile}
      })
    end

    mk.(:linked, "Foe", %{"names" => ["Hannah Lou Clark"], "type" => "Person"})
    c = mk.(:conflict, "Hannah Lou Clark", %{"type" => "Person", "country" => "United Kingdom"})

    {:ok, view, _} = live(conn, ~p"/releases/conflicts/musicbrainz")

    assert has_element?(view, "#conflict-#{c.id}-detail-wrong", "can be linked to only one")
    assert has_element?(view, "#conflict-#{c.id}-detail-alias", "same person")
    assert has_element?(view, "#conflict-#{c.id}-detail-options", "Your files are not changed")
    assert has_element?(view, "#conflict-#{c.id}-use", "artist")
  end

  test "two artist pages MusicBrainz merged into one say so", %{conn: conn} do
    a = Repo.insert!(%Artist{name: "Foe", name_key: "foe"})
    merged = %{"id" => Ecto.UUID.generate(), "name" => "Hannah Lou Clark", "names" => ["Foe"]}

    mk = fn status, name ->
      Repo.insert!(%ExternalLink{
        subject_type: "artist",
        subject_id: a.id,
        source: "musicbrainz",
        external_id: Ecto.UUID.generate(),
        name: name,
        status: status,
        origin: :tags,
        details: %{"profile" => merged}
      })
    end

    mk.(:linked, "Foe")
    c = mk.(:conflict, "Hannah Lou Clark")

    {:ok, view, _} = live(conn, ~p"/releases/conflicts/musicbrainz")

    assert has_element?(view, "#conflict-#{c.id}-detail-merged", "merged these two pages")
    assert has_element?(view, "#conflict-#{c.id}-detail-merged-names", "Foe")
    refute has_element?(view, "#conflict-#{c.id}-detail-alias")
  end

  test "the Needs attention card opens the list", %{conn: conn} do
    r = album!("Blackjazz", "Shining")
    link!(r, :linked, Ecto.UUID.generate(), "Linked")
    link!(r, :conflict, Ecto.UUID.generate(), "Tags")

    {:ok, view, _} = live(conn, ~p"/metadata")

    assert view
           |> element("#attention-musicbrainz-conflicts a, a#attention-musicbrainz-conflicts")
           |> render() =~
             "/releases/conflicts/musicbrainz"
  end

  test "an unknown source goes back to Metadata", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/metadata"}}} =
             live(conn, ~p"/releases/conflicts/nonsense")
  end

  test "a rip log answer from only some of the discs says so", %{conn: conn} do
    r = album!("Baptism", "Def FX")
    link!(r, :linked, Ecto.UUID.generate(), "Two-disc Baptism")

    c =
      Repo.insert!(%ExternalLink{
        subject_type: "release",
        subject_id: r.id,
        source: "musicbrainz",
        external_id: Ecto.UUID.generate(),
        name: "One-disc Baptism",
        status: :conflict,
        origin: :disc_id,
        details: %{"disc_check" => %{"discs" => 2, "logs" => 2, "known" => 1}}
      })

    {:ok, view, _} = live(conn, ~p"/releases/conflicts/musicbrainz")

    assert has_element?(view, "#conflict-#{c.id}-detail-coverage", "doesn't know 1 of the 2")
    refute has_element?(view, "#conflict-#{c.id}-detail-coverage", "only 2 had a rip log")
  end

  test "settles every conflict Cantella is sure about, after asking", %{conn: conn} do
    clear = fn title, artist ->
      r = album!(title, artist)
      r = r |> Ecto.Changeset.change(year: 2010, label: "Indie Recordings") |> Repo.update!()

      linked = link!(r, :linked, Ecto.UUID.generate(), "#{title} (reissue)")

      linked
      |> Ecto.Changeset.change(
        details: %{
          "facts" => %{
            "album" => title,
            "album_artist" => artist,
            "date" => "2015",
            "label" => "Other"
          }
        }
      )
      |> Repo.update!()

      c =
        link!(r, :conflict, Ecto.UUID.generate(), title)
        |> Ecto.Changeset.change(
          details: %{
            "facts" => %{
              "album" => title,
              "album_artist" => artist,
              "date" => "2010-01-18",
              "label" => "Indie Recordings"
            }
          }
        )
        |> Repo.update!()

      {r, c}
    end

    {r1, c1} = clear.("Blackjazz", "Shining")
    {_r2, c2} = clear.("Spawn", "Pyrrhon")

    {:ok, view, _} = live(conn, ~p"/releases/conflicts/musicbrainz")

    assert has_element?(view, "#settle-clear", "sure about 2")
    view |> element("#settle-clear-ask") |> render_click()
    assert has_element?(view, "#settle-clear-confirm", "Settle all 2")
    view |> element("#settle-clear-yes") |> render_click()

    assert has_element?(view, "#conflicts-empty")
    assert %ExternalLink{external_id: id} = MusicBrainz.linked("release", r1.id)
    assert id == c1.external_id
    refute is_nil(c2)
  end
end
