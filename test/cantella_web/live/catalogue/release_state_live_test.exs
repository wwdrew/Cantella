defmodule CantellaWeb.Catalogue.ReleaseStateLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.{ExternalLink, Repo}

  setup :log_in_editor

  defp remedy! do
    a = Repo.insert!(%Artist{name: "Basement Jaxx", name_key: "basement jaxx"})

    r =
      Repo.insert!(%Release{
        title: "Remedy",
        grouping_key: "remedy",
        artist_id: a.id,
        catalog_number: "XLCD 129",
        barcode: "5021456097043"
      })

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: r.id,
      source: "musicbrainz",
      external_id: Ecto.UUID.generate(),
      name: "Remedy",
      status: :linked,
      origin: :tags,
      details: %{
        "facts" => %{
          "album_artist" => "Basement Jaxx",
          "catalog_number" => "ADDCD053",
          "barcode" => "5021456097043"
        }
      }
    })

    r
  end

  test "an album page grades what it needs and lets a detail be acknowledged", %{conn: conn} do
    r = remedy!()

    {:ok, view, _} = live(conn, ~p"/releases/#{r.id}")

    assert has_element?(view, "#release-state-level", "Differs")
    assert has_element?(view, "#state-match_differs", "A detail differs")
    assert has_element?(view, "#state-no_genre", "No genre")

    view |> element("#acknowledge-match_differs") |> render_click()

    refute has_element?(view, "#state-match_differs")
    assert has_element?(view, "#acknowledged", "Match differs")

    view |> element("#unacknowledge-match_differs") |> render_click()
    assert has_element?(view, "#state-match_differs")
  end

  test "the cover's border follows the user's setting, the panel doesn't", %{
    conn: conn,
    user: user
  } do
    r = remedy!()
    scope = Cantella.Accounts.Scope.for_user(user)

    {:ok, view, _} = live(conn, ~p"/releases/#{r.id}")
    assert has_element?(view, ~s(#release-hero [style*="box-shadow"]))

    :ok = Cantella.Severity.set_borders(scope, false)
    {:ok, view, _} = live(conn, ~p"/releases/#{r.id}")
    refute has_element?(view, ~s(#release-hero [style*="box-shadow"]))
    assert has_element?(view, "#release-state-level", "Differs")
    assert Cantella.Severity.Releases.cover_states(scope) == %{}
  end

  test "a wrong match can't be waved through", %{conn: conn} do
    r = remedy!()
    # Cantella's own guess, with another number: not a link anyone vouched for.
    Repo.update_all(ExternalLink,
      set: [origin: :matched, details: %{"facts" => %{"catalog_number" => "ZZ 9"}}]
    )

    {:ok, view, _} = live(conn, ~p"/releases/#{r.id}")

    assert has_element?(view, "#release-state-level", "Wrong")
    assert has_element?(view, "#state-match_wrong")
    refute has_element?(view, "#acknowledge-match_wrong")
  end

  test "a kind of problem can be said fine on every album shown, and taken back", %{conn: conn} do
    one = remedy!()

    two =
      Repo.insert!(%Release{title: "Rooty", grouping_key: "rooty", artist_id: one.artist_id})

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: two.id,
      source: "musicbrainz",
      external_id: Ecto.UUID.generate(),
      name: "Rooty",
      status: :linked,
      origin: :tags,
      details: %{"facts" => %{"catalog_number" => "X 1"}}
    })

    Cantella.Severity.Releases.invalidate()
    {:ok, view, _} = live(conn, ~p"/releases?check=differs")

    assert has_element?(view, "#fine-panel")

    view |> form("#fine-form", %{kind: "match_differs"}) |> render_submit()
    assert has_element?(view, "#fine-list", "Remedy")
    refute has_element?(view, "#fine-list", "Rooty")

    view |> element("#fine-confirm") |> render_click()
    assert has_element?(view, "#fine-done", "1 album")
    assert Cantella.Severity.Releases.acknowledged(one.id) == ["match_differs"]

    view |> element("#fine-undo") |> render_click()
    assert Cantella.Severity.Releases.acknowledged(one.id) == []
  end
end
