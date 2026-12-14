defmodule Cantella.Tagging.ProfileTest do
  use ExUnit.Case, async: true

  import Cantella.AudioFixtures

  alias Cantella.Catalogue.TagFields
  alias Cantella.Media.Mutagen
  alias Cantella.Tagging.Profile

  @moduletag :tmp_dir

  @changes %{
    title: "Fisheye",
    artist: "Shining",
    artist_sort: "Shining",
    album: "Blackjazz",
    album_artist: "Shining",
    album_artist_sort: "Shining",
    date: "2010-01-25",
    original_date: "2010",
    genre: ["Jazz Metal", "Avant-garde"],
    compilation: false,
    track: {2, 9},
    disc: {1, 1},
    composer: "Jørgen Munkeby",
    discsubtitle: "CD 1",
    comment: "Indie Recordings remaster",
    isrc: "NO-X00-10-00002",
    release_type: "album; live",
    release_status: "official",
    language: "eng",
    script: "Latn",
    label: "Indie Recordings",
    catalog_number: "INDIE045CD",
    barcode: "7090014384515",
    media: "CD",
    country: "NO"
  }

  for {ext, format} <- [
        flac: :flac,
        mp3: :mp3,
        m4a: :m4a,
        ogg: :ogg,
        opus: :opus,
        wav: :wav,
        aiff: :aiff,
        wv: :wv
      ] do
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
               artist_sort: "Shining",
               album: "Blackjazz",
               album_artist: "Shining",
               album_artist_sort: "Shining",
               date: "2010-01-25",
               original_date: "2010",
               genre: ["Jazz Metal", "Avant-garde"],
               compilation: false,
               track_number: 2,
               track_total: 9,
               disc_number: 1,
               disc_total: 1,
               composer: "Jørgen Munkeby",
               discsubtitle: "CD 1",
               comment: "Indie Recordings remaster",
               isrc: "NOX001000002",
               release_type: "album; live",
               release_status: "official",
               language: "eng",
               script: "Latn",
               label: "Indie Recordings",
               catalog_number: "INDIE045CD",
               barcode: "7090014384515",
               media: "CD",
               country: "NO"
             } = fields
    end
  end

  for {ext, format, tag} <- [
        {:flac, :flac, "CATALOG #"},
        {:mp3, :mp3, "CatalogueNumber"}
      ] do
    test "#{ext}: an edited catalogue number replaces the file's own spelling", %{tmp_dir: dir} do
      path =
        audio_file!(Path.join(dir, "a.#{unquote(ext)}"), tags: %{unquote(tag) => "INDIE 045"})

      {:ok, %{tags: before}} = Mutagen.read(path)
      assert TagFields.extract(before).catalog_number == "INDIE 045"

      tag_format = Profile.tag_format(unquote(format))

      %{set: set, delete: delete} =
        Profile.instructions(tag_format, %{catalog_number: "INDIE045CD"}, before)

      :ok = Mutagen.write(path, tag_format, set, delete)

      {:ok, %{tags: tags}} = Mutagen.read(path)
      keys = tags |> Map.keys() |> Enum.map(&String.downcase/1)
      assert TagFields.extract(tags).catalog_number == "INDIE045CD"
      assert Enum.count(keys, &(&1 =~ "catalog")) == 1
    end
  end

  test "edition details are read in other tools' spellings, placeholders ignored" do
    # As Dirty Bomb and the Blackjazz CD carry them.
    fields =
      TagFields.extract(%{
        "CatalogueNumber" => ["KMFDM004"],
        "Label" => ["KMFDM Records"],
        "Media" => ["WEB"],
        "Barcode" => ["[None]"],
        "DISCOGS_MASTER_RELEASE_ID" => ["227594"]
      })

    assert %{
             catalog_number: "KMFDM004",
             label: "KMFDM Records",
             media: "WEB",
             barcode: nil,
             country: nil,
             discogs_master_id: "227594"
           } = fields

    assert TagFields.extract(%{"CATALOG #" => ["INDIE045CD"]}).catalog_number == "INDIE045CD"
    assert TagFields.extract(%{"TPUB" => ["Indie Recordings"]}).label == "Indie Recordings"
  end

  test "clearing a field removes its tag, aliases included", %{tmp_dir: dir} do
    path = audio_file!(Path.join(dir, "a.flac"), tags: %{album_artist: "Shining"})
    edit_tags!(path, %{"album artist" => "Shining"})

    %{set: set, delete: delete} = Profile.instructions("vorbis", %{album_artist: nil})
    :ok = Mutagen.write(path, "vorbis", set, delete)

    {:ok, %{tags: tags}} = Mutagen.read(path)
    assert TagFields.extract(tags).album_artist == nil
  end

  for {ext, format, genre_key, type_key} <- [
        {:flac, "vorbis", "GENRE", "RELEASETYPE"},
        {:ogg, "vorbis", "GENRE", "RELEASETYPE"},
        {:opus, "vorbis", "GENRE", "RELEASETYPE"},
        {:mp3, "id3", "TCON", "TXXX:MusicBrainz Album Type"},
        {:wav, "id3", "TCON", "TXXX:MusicBrainz Album Type"},
        {:aiff, "id3", "TCON", "TXXX:MusicBrainz Album Type"},
        {:m4a, "mp4", "©gen", "----:com.apple.iTunes:MusicBrainz Album Type"},
        {:wv, "ape", "Genre", "MUSICBRAINZ_ALBUMTYPE"}
      ] do
    test "#{ext}: several genres and release types are separate values", %{tmp_dir: dir} do
      path = audio_file!(Path.join(dir, "multi.#{unquote(ext)}"))
      changes = %{genre: ["Rock", "Industrial"], release_type: "album; live"}

      %{set: set, delete: delete, notices: []} = Profile.instructions(unquote(format), changes)
      :ok = Mutagen.write(path, unquote(format), set, delete)

      {:ok, %{tags: tags}} = Mutagen.read(path)
      assert tags[unquote(genre_key)] == ["Rock", "Industrial"]
      assert tags[unquote(type_key)] == ["album", "live"]
    end
  end

  test "ISRC is normalised on write and read" do
    assert %{set: %{"ISRC" => ["GBUM71505078"]}} =
             Profile.instructions("vorbis", %{isrc: "gb-um7-15-05078"})

    assert TagFields.extract(%{"TSRC" => ["GB-UM7-15-05078"]}).isrc == "GBUM71505078"
    assert TagFields.extract(%{"ISRC" => ["not-an-isrc"]}).isrc == nil
  end
end
