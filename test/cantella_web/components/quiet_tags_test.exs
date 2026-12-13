defmodule CantellaWeb.QuietTagsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias CantellaWeb.{SuggestionComponents, TaggingComponents}

  defp change(track) do
    %{
      field: :artist,
      kind: :differs,
      key: "track:#{track.id}:artist",
      ours: "Alice in Chains",
      theirs: "Alice In Chains",
      sources: ["discogs"],
      options: []
    }
  end

  test "tracks that would change the same way share a line" do
    tracks =
      for n <- 1..3, do: %{id: "t#{n}", title: "Song #{n}", track_number: n, disc_number: 1}

    html =
      render_component(&SuggestionComponents.suggested_values/1,
        id: "suggested",
        release: %{id: "r1", title: "Alice in Chains", artist: nil},
        suggestions: [],
        tracks: for(t <- tracks, do: %{track: t, changes: [change(t)]}),
        title: true,
        heading: false,
        preview: nil,
        scope: nil
      )

    assert html =~ "3 tracks"
    assert html =~ "only the capitals differ"
    # One box, sending all three.
    assert html =~ ~s(value="track:t1:artist,track:t2:artist,track:t3:artist")
    assert length(String.split(html, ~s(type="checkbox"))) == 2
  end

  test "the preview says once what every file gets" do
    file = fn n ->
      %{
        file: %Cantella.Library.AudioFile{
          id: "f#{n}",
          relative_path: "Artist/Album/0#{n}.flac",
          format: :flac
        },
        fields: %{label: {nil, "Indie Recordings"}, title: {"old #{n}", "New #{n}"}}
      }
    end

    html =
      render_component(&TaggingComponents.tag_preview/1,
        plan: %{files: [file.(1), file.(2)], unchanged: 0, unwritable: [], notices: []}
      )

    assert html =~ "On every one of these files"
    # Once, not once a file.
    assert length(String.split(html, ~s(title="Indie Recordings"))) == 2
    assert html =~ "New 1" and html =~ "New 2"
    refute html =~ "(none)"
  end

  test "codes each file gets are folded away, unless they replace one" do
    file = fn n, old ->
      %{
        file: %Cantella.Library.AudioFile{
          id: "f#{n}",
          relative_path: "Artist/Album/0#{n}.flac",
          format: :flac
        },
        fields: %{acoustid_id: {old, "acoustid-#{n}"}}
      }
    end

    html =
      render_component(&TaggingComponents.tag_preview/1,
        plan: %{
          files: [file.(1, nil), file.(2, "older")],
          unchanged: 0,
          unwritable: [],
          notices: []
        }
      )

    doc = LazyHTML.from_fragment(html)
    folded = doc |> LazyHTML.query("#preview-codes") |> LazyHTML.text()

    assert folded =~ "1 file also gets its own catalogue IDs"
    assert folded =~ "acoustid-1"
    refute folded =~ "acoustid-2"
    assert doc |> LazyHTML.query(~s([data-file="f2"])) |> LazyHTML.text() =~ "older"
  end
end
