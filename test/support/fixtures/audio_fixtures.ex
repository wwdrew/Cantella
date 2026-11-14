defmodule SongOrbit.AudioFixtures do
  @moduledoc "Tiny generated audio files, so no real music goes in the repo."

  @doc """
  Writes 50ms of silence to `path`, in the format its extension names.

  Options:
    * `:tags` - a map of ffmpeg metadata, e.g. `%{title: "Speed of Life"}`
    * `:cover` - embed a 16×16 PNG front cover (MP3 only)
    * `:args` - extra ffmpeg output options, e.g. `~w(-movflags +faststart)`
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
      ~w(-nostdin -v error -y -f lavfi -i anullsrc=r=8000:cl=mono:d=0.05) ++
        inputs ++ mapping ++ metadata ++ Keyword.get(opts, :args, []) ++ ["-f", muxer(path), path]

    {_, 0} = System.cmd("ffmpeg", args, stderr_to_stdout: true)
    path
  end

  @doc """
  Sets tags in place with mutagen's "easy" interface, as a tag editor would.
  Keys are mutagen easy keys, e.g. `%{"title" => "Low"}`.
  """
  def edit_tags!(path, tags) do
    script = """
    import sys, mutagen
    f = mutagen.File(sys.argv[1], easy=True)
    if f.tags is None:
        f.add_tags()
    for key, value in zip(sys.argv[2::2], sys.argv[3::2]):
        f[key] = value
    f.save()
    """

    args = Enum.flat_map(tags, fn {k, v} -> [k, v] end)
    python = Application.fetch_env!(:song_orbit, :python)
    {_, 0} = System.cmd(python, ["-I", "-c", script, path | args], stderr_to_stdout: true)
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
    end
  end
end
