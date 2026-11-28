defmodule Cantella.SplittingTest do
  use Cantella.DataCase, async: true

  alias Cantella.Splitting

  @moduletag :tmp_dir

  @cue """
  REM GENRE "Thrash Metal"
  REM DATE 1991
  PERFORMER "Overkill"
  TITLE "Horrorscope"
  FILE "image.flac" WAVE
    TRACK 01 AUDIO
      TITLE "Coma"
      PERFORMER "Overkill"
      INDEX 01 00:00:00
    TRACK 02 AUDIO
      TITLE "Infectious"
      PERFORMER "Overkill"
      INDEX 01 00:02:00
    TRACK 03 AUDIO
      TITLE "Blood/Money"
      PERFORMER "Overkill"
      INDEX 00 00:04:60
      INDEX 01 00:05:00
  """

  defp ffmpeg, do: System.find_executable("ffmpeg") || "ffmpeg"

  # Three tones, 2 s, 3 s and 1.5 s, as one CD-audio FLAC.
  defp image!(dir) do
    path = Path.join(dir, "image.flac")

    inputs =
      for {freq, seconds} <- [{440, 2}, {660, 3}, {880, 1.5}],
          arg <- ["-f", "lavfi", "-i", "sine=f=#{freq}:d=#{seconds}:r=44100"],
          do: arg

    {_, 0} =
      System.cmd(
        ffmpeg(),
        ~w(-v error -y) ++
          inputs ++
          [
            "-filter_complex",
            "[0:a][1:a][2:a]concat=n=3:v=0:a=1,aformat=sample_fmts=s16:channel_layouts=stereo[a]",
            "-map",
            "[a]",
            path
          ]
      )

    path
  end

  defp pcm(path) do
    {out, 0} = System.cmd(ffmpeg(), ~w(-v error -i) ++ [path] ++ ~w(-f s16le -))
    out
  end

  describe "the cue sheet" do
    test "is read for its tracks, where they start, and the disc's tags" do
      assert {:ok, cue} = Splitting.parse_cue(@cue)
      assert cue.file == "image.flac"
      assert Enum.map(cue.tracks, & &1.title) == ["Coma", "Infectious", "Blood/Money"]
      # A cue frame is 588 samples: 2 s is 150 frames.
      assert Enum.map(cue.tracks, & &1.start) == [0, 88_200, 220_500]

      assert cue.tags == %{
               genre: "Thrash Metal",
               date: "1991",
               performer: "Overkill",
               title: "Horrorscope"
             }
    end

    test "a gap before a track stays with the one before it" do
      {:ok, cue} = Splitting.parse_cue(@cue)
      {:ok, plan} = Splitting.plan(cue, 286_650)

      assert Enum.map(plan, &{&1.start, &1.finish}) == [
               {0, 88_200},
               {88_200, 220_500},
               {220_500, 286_650}
             ]
    end

    test "sheets it can't split are refused with why" do
      hidden = String.replace(@cue, "INDEX 01 00:00:00", "INDEX 01 00:01:00")
      {:ok, cue} = Splitting.parse_cue(hidden)
      assert {:error, "there's audio before track 1" <> _} = Splitting.plan(cue, 286_650)

      two_files = String.replace(@cue, "  TRACK 02", "FILE \"b.flac\" WAVE\n  TRACK 02")
      assert {:error, "its cue sheet names 2 audio files" <> _} = Splitting.parse_cue(two_files)

      data = String.replace(@cue, "TRACK 03 AUDIO", "TRACK 03 MODE1/2352")
      assert {:error, "its cue sheet has a data track"} = Splitting.parse_cue(data)

      {:ok, cue} = Splitting.parse_cue(@cue)

      assert {:error, "its cue sheet has a track starting past" <> _} =
               Splitting.plan(cue, 200_000)
    end
  end

  describe "splitting" do
    test "gives each track exactly its samples of the image, with tags", %{tmp_dir: dir} do
      image = image!(dir)
      total = byte_size(pcm(image)) |> div(4)
      assert total == 286_650

      {:ok, cue} = Splitting.parse_cue(@cue)
      {:ok, plan} = Splitting.plan(cue, total)
      out = Path.join(dir, "tracks")

      assert {:ok, tracks} = Splitting.split(image, plan, out, cue.tags)

      assert Enum.map(tracks, &Path.basename(&1.path)) == [
               "01 - Coma.flac",
               "02 - Infectious.flac",
               "03 - Blood_Money.flac"
             ]

      whole = pcm(image)

      for {track, planned} <- Enum.zip(tracks, plan) do
        expected = binary_part(whole, planned.start * 4, planned.samples * 4)
        assert pcm(track.path) == expected
      end

      {out, 0} =
        System.cmd(
          ffmpeg() |> String.replace("ffmpeg", "ffprobe"),
          ~w(-v error -show_entries format_tags -of default=nw=1) ++ [hd(tracks).path]
        )

      assert out =~ "title=Coma"
      assert out =~ "album=Horrorscope"
      assert out =~ "track=1/3"
    end

    test "never overwrites a file", %{tmp_dir: dir} do
      image = image!(dir)
      {:ok, cue} = Splitting.parse_cue(@cue)
      {:ok, plan} = Splitting.plan(cue, 286_650)
      out = Path.join(dir, "tracks")
      File.mkdir_p!(out)
      File.write!(Path.join(out, "02 - Infectious.flac"), "mine")

      assert {:error, "02 - Infectious.flac already exists" <> _} =
               Splitting.split(image, plan, out)

      assert File.read!(Path.join(out, "02 - Infectious.flac")) == "mine"
      refute File.exists?(Path.join(out, "01 - Coma.flac"))
    end

    test "checksums of the tracks are those of the image's slices", %{tmp_dir: dir} do
      image = image!(dir)
      {:ok, cue} = Splitting.parse_cue(@cue)
      {:ok, plan} = Splitting.plan(cue, 286_650)
      {:ok, tracks} = Splitting.split(image, plan, Path.join(dir, "tracks"), cue.tags)

      assert {:ok, sums} = Splitting.checksums(tracks, plan, 286_650)
      assert Enum.map(sums, & &1["number"]) == [1, 2, 3]
      assert Enum.map(sums, & &1["samples"]) == [88_200, 132_300, 66_150]

      # The Copy CRC is of the track's own PCM.
      whole = pcm(image)
      slice = binary_part(whole, 88_200 * 4, 132_300 * 4)

      assert Enum.at(sums, 1)["crc"] ==
               Integer.to_string(:erlang.crc32(slice), 16) |> String.pad_leading(8, "0")
    end
  end
end
