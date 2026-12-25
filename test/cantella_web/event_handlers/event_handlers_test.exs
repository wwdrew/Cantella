defmodule CantellaWeb.EventHandlersTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures, only: [scope_fixture: 1]

  alias CantellaWeb.EventHandlers

  setup do
    %{viewer: scope_fixture(:viewer), editor: scope_fixture(:editor)}
  end

  describe "a Viewer can change nothing, and is told so" do
    test "Discogs", %{viewer: viewer} do
      id = Ecto.UUID.generate()

      assert {:error, "You can't change Discogs links."} =
               EventHandlers.Discogs.handle("discogs-unlink", %{"id" => id}, viewer)

      assert {:error, "You can't change Discogs links."} =
               EventHandlers.Discogs.handle("discogs-confirm", %{"id" => id}, viewer)
    end

    test "MusicBrainz", %{viewer: viewer} do
      id = Ecto.UUID.generate()

      assert {:error, "You can't change MusicBrainz links."} =
               EventHandlers.MusicBrainz.handle("musicbrainz-unlink", %{"id" => id}, viewer)
    end

    test "artwork", %{viewer: viewer} do
      assert {:error, "You can't change artwork."} =
               EventHandlers.Artwork.handle(
                 "artwork-keep",
                 %{"id" => Ecto.UUID.generate()},
                 viewer
               )
    end

    test "editions", %{viewer: viewer} do
      assert {:error, _message} =
               EventHandlers.Edition.handle(
                 "edition-choose",
                 %{"id" => Ecto.UUID.generate()},
                 viewer
               )
    end
  end

  describe "suggestions" do
    test "a preview needs something ticked", %{editor: editor} do
      assert {:error, "Tick the values to write first."} =
               EventHandlers.Suggestion.handle(
                 "suggestions-preview",
                 %{"release" => "r1"},
                 editor
               )
    end

    test "what's ticked, and chosen from a source, is what the preview is asked for", %{
      editor: editor
    } do
      params = %{
        "release" => "r1",
        "use" => ["album"],
        "choose" => %{"title,artist" => "discogs", "genre" => ""}
      }

      assert {:preview, "r1", "album,title:discogs,artist:discogs"} =
               EventHandlers.Suggestion.handle("suggestions-preview", params, editor)
    end
  end

  test "an unknown completionist level is refused rather than made into an atom", %{
    editor: editor
  } do
    assert_raise FunctionClauseError, fn ->
      EventHandlers.Discogs.handle(
        "discogs-completionist",
        %{"level" => "nonsense", "subject" => "x", "choice" => "on"},
        editor
      )
    end
  end
end
