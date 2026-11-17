defmodule SongOrbit.RipLogs.PlacementTest do
  use ExUnit.Case, async: true

  alias SongOrbit.RipLogs.Placement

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
end
