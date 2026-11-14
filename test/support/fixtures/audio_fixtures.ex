defmodule SongOrbit.AudioFixtures do
  @moduledoc "Tiny generated audio files, so no real music goes in the repo."

  @doc """
  Writes silence to `path`, in the format its extension names.

  Options:
    * `:tags` - a map of ffmpeg metadata, e.g. `%{title: "Speed of Life"}`
    * `:cover` - embed a 16×16 PNG front cover (MP3 only)
    * `:args` - extra ffmpeg output options, e.g. `~w(-movflags +faststart)`
    * `:seconds` - how long (default 0.05)
  """
  def audio_file!(path, opts \\ []) do
    File.mkdir_p!(Path.dirname(path))

    metadata =
      opts
      |> Keyword.get(:tags, %{})
      |> Enum.flat_map(fn {k, v} -> ["-metadata", "#{k}=#{v}"] end)

    {inputs, mapping} =
      if opts[:cover] do
        {["-i", cover!(path)],
         ~w(-map 0 -map 1 -c:v copy -id3v2_version 3) ++
           ["-metadata:s:v", "comment=Cover (front)"]}
      else
        {[], []}
      end

    args =
      ~w(-nostdin -v error -y -f lavfi -i) ++
        ["anullsrc=r=8000:cl=mono:d=#{Keyword.get(opts, :seconds, 0.05)}"] ++
        inputs ++
        mapping ++
        codec(path) ++ metadata ++ Keyword.get(opts, :args, []) ++ ["-f", muxer(path), path]

    {_, 0} = System.cmd("ffmpeg", args, stderr_to_stdout: true)
    path
  end

  @doc """
  Sets tags in place with mutagen's "easy" interface, as a tag editor would.
  Keys are mutagen easy keys, e.g. `%{"title" => "Low"}`.
  """
  def edit_tags!(path, tags) do
    # Tags go through a file: Linux caps a single argument at 128 KB.
    script = """
    import json, sys, mutagen
    f = mutagen.File(sys.argv[1], easy=True)
    if f.tags is None:
        f.add_tags()
    with open(sys.argv[2]) as tags:
        for key, value in json.load(tags).items():
            f[key] = value
    f.save()
    """

    tags_file = path <> ".tags.json"
    File.write!(tags_file, JSON.encode!(tags))
    python = Application.fetch_env!(:song_orbit, :python)
    {_, 0} = System.cmd(python, ["-I", "-c", script, path, tags_file], stderr_to_stdout: true)
    File.rm!(tags_file)
    path
  end

  defp cover!(path) do
    cover = path <> ".cover.png"

    {_, 0} =
      System.cmd(
        "ffmpeg",
        ~w(-nostdin -v error -y -f lavfi -i color=c=red:s=16x16 -frames:v 1) ++ [cover],
        stderr_to_stdout: true
      )

    cover
  end

  defp muxer(path) do
    case path |> Path.extname() |> String.downcase() do
      ".flac" -> "flac"
      ".mp3" -> "mp3"
      ".m4a" -> "ipod"
      ".ogg" -> "ogg"
      ".opus" -> "opus"
    end
  end

  # ffmpeg's own Vorbis encoder is in every build, but stereo-only and
  # marked experimental.
  defp codec(path) do
    case path |> Path.extname() |> String.downcase() do
      ".ogg" -> ~w(-c:a vorbis -strict -2 -ac 2)
      ".opus" -> ~w(-c:a libopus)
      _ -> []
    end
  end
end
