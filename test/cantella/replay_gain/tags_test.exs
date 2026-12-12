defmodule Cantella.ReplayGain.TagsTest do
  use ExUnit.Case, async: true

  import Cantella.AudioFixtures

  alias Cantella.Media.Mutagen
  alias Cantella.ReplayGain.Tags
  alias Cantella.Tagging.Profile

  @moduletag :tmp_dir

  for {extension, format} <- [wv: :wv, wav: :wav, aiff: :aiff] do
    test "#{extension} files take ReplayGain and give it back", %{tmp_dir: dir} do
      path = audio_file!(Path.join(dir, "a.#{unquote(extension)}"))
      format = unquote(format)
      file = %{format: format, tags: %{}}

      %{set: set, delete: delete} =
        Tags.write(file, %{"lufs" => -10.0, "peak" => 0.5}, %{lufs: -12.0, peak: 0.9})

      :ok = Mutagen.write(path, Profile.tag_format(format), set, delete)
      {:ok, %{tags: tags}} = Mutagen.read(path)

      assert %{track_gain: -8.0, track_peak: 0.5, album_gain: -6.0, album_peak: 0.9} =
               Tags.read(%{format: format, tags: tags})
    end
  end
end
