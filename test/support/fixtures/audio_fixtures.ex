defmodule SongOrbit.AudioFixtures do
  @moduledoc "Tiny generated audio files, so no real music goes in the repo."

  @doc "Writes 50ms of silence to `path`, in the format its extension names."
  def audio_file!(path) do
    File.mkdir_p!(Path.dirname(path))
    args = ~w(-v error -y -f lavfi -i anullsrc=r=8000:cl=mono -t 0.05 -f) ++ [muxer(path), path]
    {_, 0} = System.cmd("ffmpeg", args, stderr_to_stdout: true)
    path
  end

  defp muxer(path) do
    case path |> Path.extname() |> String.downcase() do
      ".flac" -> "flac"
      ".mp3" -> "mp3"
      ".m4a" -> "ipod"
    end
  end
end
