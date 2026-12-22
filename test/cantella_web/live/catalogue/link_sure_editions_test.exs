defmodule CantellaWeb.Catalogue.LinkSureEditionsTest do
  # Contacts are app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.MusicBrainzFixtures

  alias Cantella.{MusicBrainz, Repo}
  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.Editions.{Candidate, Search}

  setup :log_in_editor

  setup do
    connect_musicbrainz()
    stub_musicbrainz()
    :ok
  end

  defp waiting!(title, candidates) do
    artist = Repo.insert!(%Artist{name: "Artist #{title}", name_key: "artist #{title}"})

    release =
      Repo.insert!(%Release{title: title, grouping_key: "k #{title}", artist_id: artist.id})

    search =
      Repo.insert!(%Search{
        release_id: release.id,
        source: "musicbrainz",
        searched_at: DateTime.utc_now(:second),
        outcome: :waiting
      })

    for {{id, agrees}, n} <- Enum.with_index(candidates) do
      Repo.insert!(%Candidate{
        search_id: search.id,
        external_id: id,
        title: title,
        year: 1999,
        position: n,
        agrees: agrees
      })
    end

    release
  end

  test "links every release with one sure match and nothing else close, after asking", %{
    conn: conn
  } do
    sure_a = Ecto.UUID.generate()
    sure_b = Ecto.UUID.generate()

    a = waiting!("Alpha", [{sure_a, ["disc_id"]}, {Ecto.UUID.generate(), ["year"]}])
    b = waiting!("Bravo", [{sure_b, ["disc_id"]}])

    # Two close candidates: not sure, so left for the person.
    c =
      waiting!("Charlie", [
        {Ecto.UUID.generate(), ["disc_id"]},
        {Ecto.UUID.generate(), ["disc_id"]}
      ])

    {:ok, view, _} = live(conn, ~p"/releases/musicbrainz")

    assert has_element?(view, "#musicbrainz-link-sure", "2 of these have one clear match")
    refute has_element?(view, "#musicbrainz-link-sure", "Charlie")

    view |> element("#musicbrainz-link-sure-ask") |> render_click()
    assert has_element?(view, "#musicbrainz-link-sure-confirm", "Link all 2")
    view |> element("#musicbrainz-link-sure-yes") |> render_click()

    assert %{external_id: ^sure_a} = MusicBrainz.linked("release", a.id)
    assert %{external_id: ^sure_b} = MusicBrainz.linked("release", b.id)
    assert is_nil(MusicBrainz.linked("release", c.id))
  end
end
