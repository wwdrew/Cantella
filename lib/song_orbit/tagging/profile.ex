defmodule SongOrbit.Tagging.Profile do
  @moduledoc """
  How each editable field is stored in each tag format (ADR-0009), with the
  names other players expect, following MusicBrainz Picard:

  | Field | Vorbis comments (FLAC, Ogg) | ID3v2.4 (MP3) | MP4 (M4A) |
  |---|---|---|---|
  | title | TITLE | TIT2 | ©nam |
  | artist | ARTIST | TPE1 | ©ART |
  | album | ALBUM | TALB | ©alb |
  | album_artist | ALBUMARTIST | TPE2 | aART |
  | date | DATE | TDRC | ©day |
  | original_date | ORIGINALDATE | TDOR | ----:com.apple.iTunes:ORIGINALDATE |
  | genre | GENRE, one per genre | TCON, several values | ©gen, one `; `-joined value |
  | compilation | COMPILATION=1 | TCMP=1 | cpil |
  | track | TRACKNUMBER, TRACKTOTAL | TRCK n/total | trkn |
  | disc | DISCNUMBER, DISCTOTAL | TPOS n/total | disk |
  | release_mbid | MUSICBRAINZ_ALBUMID | TXXX:MusicBrainz Album Id | ----:com.apple.iTunes:MusicBrainz Album Id |
  | release_group_mbid | MUSICBRAINZ_RELEASEGROUPID | TXXX:MusicBrainz Release Group Id | ----:com.apple.iTunes:MusicBrainz Release Group Id |
  | album_artist_mbid | MUSICBRAINZ_ALBUMARTISTID | TXXX:MusicBrainz Album Artist Id | ----:com.apple.iTunes:MusicBrainz Album Artist Id |

  Changes are a map of field to new value; nil or "" (or [] for genre)
  removes the field. `track` and `disc` take `{number, total}`.
  """

  @fields ~w(title artist album album_artist date original_date genre compilation track disc
             release_mbid release_group_mbid album_artist_mbid)a
  def fields, do: @fields

  @doc "The tag format a file of `format` is written in."
  def tag_format(format) when format in [:flac, :ogg, :opus], do: "vorbis"
  def tag_format(:mp3), do: "id3"
  def tag_format(:m4a), do: "mp4"

  @vorbis %{
    title: ["TITLE"],
    artist: ["ARTIST"],
    album: ["ALBUM"],
    album_artist: ["ALBUMARTIST", "ALBUM ARTIST", "ALBUM_ARTIST"],
    date: ["DATE"],
    original_date: ["ORIGINALDATE"],
    genre: ["GENRE"],
    compilation: ["COMPILATION"],
    track: ["TRACKNUMBER", "TRACKTOTAL", "TOTALTRACKS"],
    disc: ["DISCNUMBER", "DISCTOTAL", "TOTALDISCS"],
    release_mbid: ["MUSICBRAINZ_ALBUMID"],
    release_group_mbid: ["MUSICBRAINZ_RELEASEGROUPID"],
    album_artist_mbid: ["MUSICBRAINZ_ALBUMARTISTID"]
  }

  @id3 %{
    title: ["TIT2"],
    artist: ["TPE1"],
    album: ["TALB"],
    album_artist: ["TPE2"],
    date: ["TDRC", "TYER", "TDAT"],
    original_date: ["TDOR"],
    genre: ["TCON"],
    compilation: ["TCMP"],
    track: ["TRCK"],
    disc: ["TPOS"],
    release_mbid: ["TXXX:MusicBrainz Album Id"],
    release_group_mbid: ["TXXX:MusicBrainz Release Group Id"],
    album_artist_mbid: ["TXXX:MusicBrainz Album Artist Id"]
  }

  @mp4 %{
    title: ["©nam"],
    artist: ["©ART"],
    album: ["©alb"],
    album_artist: ["aART"],
    date: ["©day"],
    original_date: ["----:com.apple.iTunes:ORIGINALDATE"],
    genre: ["©gen"],
    compilation: ["cpil"],
    track: ["trkn"],
    disc: ["disk"],
    release_mbid: ["----:com.apple.iTunes:MusicBrainz Album Id"],
    release_group_mbid: ["----:com.apple.iTunes:MusicBrainz Release Group Id"],
    album_artist_mbid: ["----:com.apple.iTunes:MusicBrainz Album Artist Id"]
  }

  @doc "Every tag key that holds `field` in `tag_format`, the written one first."
  def keys("vorbis", field), do: Map.fetch!(@vorbis, field)
  def keys("id3", field), do: Map.fetch!(@id3, field)
  def keys("mp4", field), do: Map.fetch!(@mp4, field)

  @doc "Whether a tag key (any case) holds one of the editable fields."
  def editable_key?(tag_format, key) do
    key = String.downcase(key)

    Enum.any?(@fields, fn field ->
      key in Enum.map(keys(tag_format, field), &String.downcase/1)
    end)
  end

  @doc """
  What to send the tag writer for `changes`: keys to set, keys to delete,
  and notices where the format can't hold a value as given.
  """
  def instructions(tag_format, changes) do
    Enum.reduce(changes, %{set: %{}, delete: [], notices: []}, fn {field, value}, acc ->
      apply_change(acc, tag_format, field, blank(value))
    end)
  end

  defp apply_change(acc, tag_format, field, nil),
    do: %{acc | delete: acc.delete ++ keys(tag_format, field)}

  defp apply_change(acc, "vorbis", :track, {n, total}),
    do: numbered(acc, ["TRACKNUMBER", "TRACKTOTAL"], ["TOTALTRACKS"], n, total)

  defp apply_change(acc, "vorbis", :disc, {n, total}),
    do: numbered(acc, ["DISCNUMBER", "DISCTOTAL"], ["TOTALDISCS"], n, total)

  defp apply_change(acc, "id3", field, {n, total}) when field in [:track, :disc] do
    value = if total, do: "#{n}/#{total}", else: "#{n}"
    put(acc, hd(keys("id3", field)), [value])
  end

  defp apply_change(acc, "mp4", field, {n, total}) when field in [:track, :disc],
    do: put(acc, hd(keys("mp4", field)), [n, total || 0])

  defp apply_change(acc, "id3", :date, value),
    do: %{put(acc, "TDRC", [value]) | delete: acc.delete ++ ["TYER", "TDAT"]}

  defp apply_change(acc, tag_format, :compilation, true),
    do: put(acc, hd(keys(tag_format, :compilation)), ["1"])

  defp apply_change(acc, tag_format, :compilation, false),
    do: %{acc | delete: acc.delete ++ keys(tag_format, :compilation)}

  defp apply_change(acc, "mp4", :genre, [_, _ | _] = genres) do
    joined = Enum.join(genres, "; ")

    %{
      put(acc, "©gen", [joined])
      | notices: acc.notices ++ ["M4A holds one genre, so it's written as \"#{joined}\""]
    }
  end

  defp apply_change(acc, tag_format, :genre, genres),
    do: put(acc, hd(keys(tag_format, :genre)), genres)

  defp apply_change(acc, "vorbis", :album_artist, value),
    do: %{
      put(acc, "ALBUMARTIST", [value])
      | delete: acc.delete ++ ["ALBUM ARTIST", "ALBUM_ARTIST"]
    }

  defp apply_change(acc, tag_format, field, value),
    do: put(acc, hd(keys(tag_format, field)), [value])

  defp numbered(acc, [number_key, total_key], aliases, n, total) do
    acc = put(acc, number_key, [n])
    acc = %{acc | delete: acc.delete ++ aliases}
    if total, do: put(acc, total_key, [total]), else: %{acc | delete: acc.delete ++ [total_key]}
  end

  defp put(acc, key, values), do: %{acc | set: Map.put(acc.set, key, values)}

  defp blank(value) when value in [nil, "", []], do: nil
  defp blank({nil, _total}), do: nil
  defp blank(value) when is_binary(value), do: if(String.trim(value) == "", do: nil, else: value)
  defp blank(value), do: value
end
