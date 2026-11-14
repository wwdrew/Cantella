defmodule SongOrbit.Tagging.ProfileTest do
  use ExUnit.Case, async: true

  import SongOrbit.AudioFixtures

  alias SongOrbit.Catalogue.TagFields
  alias SongOrbit.Media.Mutagen
  alias SongOrbit.Tagging.Profile

  @moduletag :tmp_dir

  @changes %{
    title: "Fisheye",
    artist: "Shining",
    album: "Blackjazz",
    album_artist: "Shining",
    date: "2010-01-25",
    original_date: "2010",
    genre: ["Jazz Metal", "Avant-garde"],
    compilation: false,
    track: {2, 9},
    disc: {1, 1}
  }

  for {ext, format} <- [flac: :flac, mp3: :mp3, m4a: :m4a, ogg: :ogg, opus: :opus] do
    test "#{ext}: every field written through its profile reads back", %{tmp_dir: dir} do
      path =
        audio_file!(Path.join(dir, "a.#{unquote(ext)}"),
          tags: %{title: "old", album_artist: "old", genre: "old", track: "7"}
        )

      tag_format = Profile.tag_format(unquote(format))
      %{set: set, delete: delete} = Profile.instructions(tag_format, @changes)
      assert :ok = Mutagen.write(path, tag_format, set, delete)

      {:ok, %{tags: tags}} = Mutagen.read(path)
      fields = TagFields.extract(tags)

      assert %{
               title: "Fisheye",
               artist: "Shining",
               album: "Blackjazz",
               album_artist: "Shining",
               date: "2010-01-25",
               original_date: "2010",
               genre: ["Jazz Metal", "Avant-garde"],
               compilation: false,
               track_number: 2,
               track_total: 9,
               disc_number: 1,
               disc_total: 1
             } = fields
    end
  end

  test "clearing a field removes its tag, aliases included", %{tmp_dir: dir} do
    path = audio_file!(Path.join(dir, "a.flac"), tags: %{album_artist: "Shining"})
    edit_tags!(path, %{"album artist" => "Shining"})

    %{set: set, delete: delete} = Profile.instructions("vorbis", %{album_artist: nil})
    :ok = Mutagen.write(path, "vorbis", set, delete)

    {:ok, %{tags: tags}} = Mutagen.read(path)
    assert TagFields.extract(tags).album_artist == nil
  end

  test "M4A says when several genres become one" do
    assert %{notices: [notice]} = Profile.instructions("mp4", %{genre: ["Jazz", "Metal"]})
    assert notice =~ "Jazz; Metal"
    assert %{notices: []} = Profile.instructions("vorbis", %{genre: ["Jazz", "Metal"]})
  end
end
