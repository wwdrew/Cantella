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
end
