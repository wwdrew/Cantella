defmodule Cantella.RipLogs.PlacementTest do
  use ExUnit.Case, async: true

  alias Cantella.RipLogs.Placement

  defp session(lengths, names \\ nil) do
    {toc, _} =
      Enum.map_reduce(Enum.with_index(lengths, 1), 0, fn {len, n}, start ->
        {%{"track" => n, "start" => start, "end" => start + len - 1}, start + len}
      end)

    names = names || Enum.map(1..length(lengths), &"#{&1}.wav")

    %{
      "toc" => toc,
      "tracks" =>
        for({name, n} <- Enum.with_index(names, 1), do: %{"number" => n, "filename" => name})
    }
  end

  defp disc(n, lengths, prefix \\ "") do
    %{
      disc: n,
      tracks:
        for {len, i} <- Enum.with_index(lengths, 1) do
          %{
            number: i,
            files: [%{id: "#{n}-#{i}", name: "#{prefix}#{i}.flac", samples: len && len * 588}]
          }
        end
    }
  end

  test "exact lengths, track for track, place it" do
    assert %{disc: 2, unplaced: nil, session: %{"tracks" => [a, b]}} =
             Placement.place(session([5, 7]), [disc(1, [5, 8]), disc(2, [5, 7])])

    assert a["audio_file_ids"] == ["2-1"]
    assert b["audio_file_ids"] == ["2-2"]
  end

  test "an enhanced CD's data track isn't one of the files" do
    assert %{disc: 1} = Placement.place(session([5, 7, 900]) |> drop_ripped(3), [disc(1, [5, 7])])
  end

  defp drop_ripped(session, n),
    do: Map.update!(session, "tracks", &Enum.reject(&1, fn t -> t["number"] == n end))

  # Animals: the log's first track starts at sector 33, but its file begins at
  # sector 0, so it holds that short gap too.
  test "a first track whose file includes the gap before it still places" do
    session = session([5, 7])

    session =
      update_in(session, ["toc"], fn [a, b] -> [%{a | "start" => 33, "end" => 37 + 33}, b] end)

    session = update_in(session, ["toc"], fn [a, b] -> [a, %{b | "start" => 71, "end" => 77}] end)

    # Track 1: sectors 0-70 (71 long), track 2: 71-77 (7 long).
    assert %{disc: 1, unplaced: nil, session: %{"tracks" => [a, b]}} =
             Placement.place(session, [disc(1, [71, 7])])

    assert a["audio_file_ids"] == ["1-1"]
    assert b["audio_file_ids"] == ["1-2"]

    # Still nothing for a disc that doesn't fit either way.
    assert %{disc: nil} = Placement.place(session, [disc(1, [72, 7])])
  end

  test "gaps handled differently: only the whole length matches, and that still places it" do
    assert %{disc: 1} = Placement.place(session([5, 7]), [disc(1, [6, 6])])
  end

  test "two discs of the same lengths: the file names the log records decide" do
    discs = [disc(1, [5, 7], "a"), disc(2, [5, 7], "b")]

    assert %{disc: 2} = Placement.place(session([5, 7], ["b1.wav", "b2.wav"]), discs)

    assert %{disc: nil, unplaced: "It fits more than one disc here"} =
             Placement.place(session([5, 7], ["x.wav", "y.wav"]), discs)
  end

  test "nothing fitting, or no lengths to go by" do
    assert %{unplaced: "It doesn't match any disc here"} =
             Placement.place(session([5, 7]), [disc(1, [5, 7, 9])])

    assert %{unplaced: "Its files' exact lengths couldn't be read"} =
             Placement.place(session([5, 7]), [disc(1, [nil, nil])])
  end

  test "a whole-disc rip split along its cue sheet places on its tracks, in order" do
    session =
      session([5, 7])
      |> Map.merge(%{"range" => true, "tracks" => [], "image" => %{"copy_crc" => "ABCD1234"}})

    assert %{disc: 2, unplaced: nil, session: placed} =
             Placement.place(session, [disc(1, [5, 8]), disc(2, [5, 7])])

    assert placed["image"]["audio_file_ids"] == ["2-1", "2-2"]
    assert placed["image"]["copy_crc"] == "ABCD1234"
    assert placed["audio_tracks"] == 2

    assert [%{"number" => 1, "position" => 1, "audio_file_ids" => ["2-1"]}, %{"position" => 2}] =
             placed["tracks"]

    # Still one file as long as the disc, when there is one.
    assert %{disc: 1, session: %{"image" => %{"audio_file_ids" => ["1-1"]}}} =
             Placement.place(session, [disc(1, [12])])

    assert %{disc: nil, unplaced: "It doesn't match any disc here"} =
             Placement.place(session, [disc(1, [6, 7])])
  end
end
