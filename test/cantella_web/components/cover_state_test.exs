defmodule CantellaWeb.CoverStateTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias CantellaWeb.CatalogueComponents

  @differs %{
    level: :differs,
    work: 1.5,
    reasons: [%{kind: :match_differs, level: :differs, title: "A detail differs"}]
  }
  @wrong %{
    level: :wrong,
    work: 6.0,
    reasons: [%{kind: :match_wrong, level: :wrong, title: "The link looks wrong"}]
  }

  test "a finished album has no border" do
    html = render_component(&CatalogueComponents.cover/1, alt: "Remedy", state: nil)
    refute html =~ "box-shadow"
  end

  test "notes alone give no border" do
    note = %{
      level: :note,
      work: 0.5,
      reasons: [%{kind: :no_genre, level: :note, title: "No genre"}]
    }

    html = render_component(&CatalogueComponents.cover/1, alt: "Remedy", state: note)
    refute html =~ "box-shadow"
  end

  test "an album with work to do has a border, redder with more, and says why" do
    yellow = render_component(&CatalogueComponents.cover/1, alt: "Remedy", state: @differs)
    red = render_component(&CatalogueComponents.cover/1, alt: "Remedy", state: @wrong)

    assert yellow =~ "box-shadow"
    assert yellow =~ "hsl(39"
    assert red =~ "hsl(0 "
    assert yellow =~ "1 thing to look at: A detail differs"
  end

  test "an artist's portrait keeps its ring and sits the border outside it" do
    html =
      render_component(&CatalogueComponents.artist_portrait/1,
        name: "Shihad",
        score: %{owned: 1, total: 2},
        state: @wrong
      )

    assert html =~ "0 0 0 6px transparent, 0 0 0 9px hsl(0 "
  end
end
