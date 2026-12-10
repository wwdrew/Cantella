defmodule CantellaWeb.Catalogue.DuplicateArtistsLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import CantellaWeb.WorklistHelpers

  alias Cantella.Repo
  alias Cantella.Catalogue.{Artist, Release}

  setup :log_in_editor

  defp artist!(attrs),
    do: Repo.insert!(struct(Artist, Map.merge(%{name: "Shihad", name_key: "shihad"}, attrs)))

  defp release!(artist, title),
    do:
      Repo.insert!(%Release{
        title: title,
        artist_id: artist.id,
        grouping_key: "tags:shihad|#{title}|#{System.unique_integer([:positive])}"
      })

  setup do
    linked = artist!(%{musicbrainz_id: Ecto.UUID.generate()})
    plain = artist!(%{})
    release!(linked, "Old Gods")
    release!(plain, "Killjoy")
    %{linked: linked, plain: plain}
  end

  defp open(view), do: open_artists(view)

  test "is warned about on the Overview", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/")
    render_async(view, 5_000)

    assert has_element?(view, "#attention-duplicate-artists", "Shihad")
    assert has_element?(view, ~s(#attention-duplicate-artists a[href="/artists/duplicates"]))
  end

  test "lists the entries with the linked one chosen", %{conn: conn, linked: linked} do
    {:ok, view, _} = live(conn, ~p"/artists/duplicates")
    open(view)

    assert has_element?(view, "#duplicate-artists", "Linked to MusicBrainz")
    assert has_element?(view, ~s(input[name=keep][value="#{linked.id}"][checked]))
  end

  test "merges into the one ticked", %{conn: conn, linked: linked, plain: plain} do
    {:ok, view, _} = live(conn, ~p"/artists/duplicates")
    open(view)

    view |> element("form[id^=duplicates-form]") |> render_submit(%{keep: linked.id})

    assert Repo.get(Artist, plain.id) == nil
    assert has_element?(view, "#duplicates-empty")
    assert Repo.get_by!(Release, title: "Killjoy").artist_id == linked.id
  end

  test "says they're different, and stops flagging them", %{conn: conn, plain: plain} do
    {:ok, view, _} = live(conn, ~p"/artists/duplicates")
    open(view)

    view |> element("button", "These are different artists") |> render_click()

    assert has_element?(view, "#duplicates-empty")
    assert Repo.get(Artist, plain.id)
  end

  test "two different MusicBrainz IDs are two artists, not a duplicate", %{conn: conn} do
    artist!(%{name: "Nirvana", name_key: "nirvana", musicbrainz_id: Ecto.UUID.generate()})
    artist!(%{name: "Nirvana", name_key: "nirvana", musicbrainz_id: Ecto.UUID.generate()})

    {:ok, view, _} = live(conn, ~p"/artists/duplicates")
    open(view)
    refute render(view) =~ "Nirvana"
  end
end
