defmodule CantellaWeb.TagComponentsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Cantella.Tagging
  alias CantellaWeb.TagComponents

  test "every tag Cantella edits has an explanation" do
    for field <- Tagging.fields(), do: assert(Tagging.help(field), "no help for #{field}")
  end

  test "a tag name carries its explanation, however it's named" do
    for field <- [:original_date, "original_date"] do
      html = render_component(&TagComponents.tag_name/1, field: field)
      assert html =~ "original date"
      assert html =~ "When the music first came out"
    end
  end

  test "a tag Cantella doesn't edit is just its name" do
    html = render_component(&TagComponents.tag_name/1, field: "TXXX:Mood")
    assert html =~ "TXXX:Mood"
    refute html =~ "title="
  end
end
