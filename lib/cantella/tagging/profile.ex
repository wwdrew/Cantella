defmodule Cantella.Tagging.Profile do
  @moduledoc """
  How each editable field is stored in each tag format (ADR-0009), with the
  names other players expect, following MusicBrainz Picard:

  | Field | Vorbis comments (FLAC, Ogg) | ID3v2.4 (MP3) | MP4 (M4A) |
  |---|---|---|---|
  | title | TITLE | TIT2 | ©nam |
  | artist | ARTIST | TPE1 | ©ART |
  | album | ALBUM | TALB | ©alb |
  | album_artist | ALBUMARTIST | TPE2 | aART |
  | album_artist_sort | ALBUMARTISTSORT | TSO2 | soaa |
  | date | DATE | TDRC | ©day |
  | original_date | ORIGINALDATE | TDOR | ----:com.apple.iTunes:ORIGINALDATE |
  | genre | GENRE, one per genre | TCON, several values | ©gen, one `; `-joined value |
  | compilation | COMPILATION=1 | TCMP=1 | cpil |
  | track | TRACKNUMBER, TRACKTOTAL | TRCK n/total | trkn |
  | disc | DISCNUMBER, DISCTOTAL | TPOS n/total | disk |
  | artist_sort | ARTISTSORT | TSOP | soar |
  | composer | COMPOSER | TCOM | ©wrt |
  | discsubtitle | DISCSUBTITLE | TSST | ----:com.apple.iTunes:DISCSUBTITLE |
  | comment | COMMENT | COMM | ©cmt |
  | isrc | ISRC | TSRC | ----:com.apple.iTunes:ISRC |
  | release_mbid | MUSICBRAINZ_ALBUMID | TXXX:MusicBrainz Album Id | ----:com.apple.iTunes:MusicBrainz Album Id |
  | release_group_mbid | MUSICBRAINZ_RELEASEGROUPID | TXXX:MusicBrainz Release Group Id | ----:com.apple.iTunes:MusicBrainz Release Group Id |
  | album_artist_mbid | MUSICBRAINZ_ALBUMARTISTID | TXXX:MusicBrainz Album Artist Id | ----:com.apple.iTunes:MusicBrainz Album Artist Id |
  | label | LABEL | TPUB | ----:com.apple.iTunes:LABEL |
  | catalog_number | CATALOGNUMBER | TXXX:CATALOGNUMBER | ----:com.apple.iTunes:CATALOGNUMBER |
  | barcode | BARCODE | TXXX:BARCODE | ----:com.apple.iTunes:BARCODE |
  | media | MEDIA | TMED | ----:com.apple.iTunes:MEDIA |
  | country | RELEASECOUNTRY | TXXX:MusicBrainz Album Release Country | ----:com.apple.iTunes:MusicBrainz Album Release Country |
  | release_type | RELEASETYPE, one per type | TXXX:MusicBrainz Album Type | ----:com.apple.iTunes:MusicBrainz Album Type |
  | release_status | RELEASESTATUS | TXXX:MusicBrainz Album Status | ----:com.apple.iTunes:MusicBrainz Album Status |
  | language | LANGUAGE | TLAN | ----:com.apple.iTunes:LANGUAGE |
  | script | SCRIPT | TXXX:SCRIPT | ----:com.apple.iTunes:SCRIPT |
  | discogs_release_id | DISCOGS_RELEASE_ID | TXXX:DISCOGS_RELEASE_ID | ----:com.apple.iTunes:DISCOGS_RELEASE_ID |
  | discogs_master_id | DISCOGS_MASTER_RELEASE_ID | TXXX:DISCOGS_MASTER_RELEASE_ID | ----:com.apple.iTunes:DISCOGS_MASTER_RELEASE_ID |
  | recording_mbid | MUSICBRAINZ_TRACKID | UFID:http://musicbrainz.org | ----:com.apple.iTunes:MusicBrainz Track Id |
  | release_track_mbid | MUSICBRAINZ_RELEASETRACKID | TXXX:MusicBrainz Release Track Id | ----:com.apple.iTunes:MusicBrainz Release Track Id |
  | artist_mbid | MUSICBRAINZ_ARTISTID | TXXX:MusicBrainz Artist Id | ----:com.apple.iTunes:MusicBrainz Artist Id |
  | acoustid_id | ACOUSTID_ID | TXXX:Acoustid Id | ----:com.apple.iTunes:Acoustid Id |

  Picard has no Discogs tags; these are the names Discogs taggers use.

  A field's other keys are spellings other tools use. Setting a field
  writes its first key and removes any other spelling the file holds, so
  it never carries two catalogue numbers.

  Changes are a map of field to new value; nil or "" (or [] for genre)
  removes the field. `track` and `disc` take `{number, total}`.
  """

  @fields ~w(title artist artist_sort album album_artist album_artist_sort date original_date
             genre compilation track disc composer discsubtitle comment isrc
             release_type release_status language script
             release_mbid release_group_mbid album_artist_mbid
             label catalog_number barcode media country discogs_release_id discogs_master_id
             recording_mbid release_track_mbid artist_mbid acoustid_id)a
  def fields, do: @fields

  @writable [:flac, :mp3, :m4a, :ogg, :opus]

  @doc "Whether Cantella can write tags for this file format yet."
  def writable_format?(format) when format in @writable, do: true
  def writable_format?(_format), do: false

  @doc "The tag format a file of `format` is written in, or nil when not writable."
  def tag_format(format) when format in [:flac, :ogg, :opus], do: "vorbis"
  def tag_format(:mp3), do: "id3"
  def tag_format(:m4a), do: "mp4"
  def tag_format(_format), do: nil

  @vorbis %{
    title: ["TITLE"],
    artist: ["ARTIST"],
    artist_sort: ["ARTISTSORT"],
    album: ["ALBUM"],
    album_artist: ["ALBUMARTIST", "ALBUM ARTIST", "ALBUM_ARTIST"],
    album_artist_sort: ["ALBUMARTISTSORT"],
    date: ["DATE"],
    original_date: ["ORIGINALDATE"],
    genre: ["GENRE"],
    compilation: ["COMPILATION"],
    track: ["TRACKNUMBER", "TRACKTOTAL", "TOTALTRACKS"],
    disc: ["DISCNUMBER", "DISCTOTAL", "TOTALDISCS"],
    composer: ["COMPOSER"],
    discsubtitle: ["DISCSUBTITLE", "SETSUBTITLE"],
    comment: ["COMMENT", "DESCRIPTION"],
    isrc: ["ISRC"],
    release_mbid: ["MUSICBRAINZ_ALBUMID"],
    release_group_mbid: ["MUSICBRAINZ_RELEASEGROUPID"],
    album_artist_mbid: ["MUSICBRAINZ_ALBUMARTISTID"],
    label: ["LABEL", "ORGANIZATION", "PUBLISHER"],
    catalog_number: [
      "CATALOGNUMBER",
      "CATALOG #",
      "CATALOGUE #",
      "CATALOGUENUMBER",
      "CATALOG NUMBER",
      "CATALOGUE NUMBER",
      "CATNO"
    ],
    barcode: ["BARCODE", "UPC", "EAN"],
    media: ["MEDIA", "SOURCEMEDIA"],
    country: ["RELEASECOUNTRY"],
    release_type: ["RELEASETYPE"],
    release_status: ["RELEASESTATUS"],
    language: ["LANGUAGE"],
    script: ["SCRIPT"],
    discogs_release_id: ["DISCOGS_RELEASE_ID"],
    discogs_master_id: ["DISCOGS_MASTER_RELEASE_ID"],
    recording_mbid: ["MUSICBRAINZ_TRACKID"],
    release_track_mbid: ["MUSICBRAINZ_RELEASETRACKID"],
    artist_mbid: ["MUSICBRAINZ_ARTISTID"],
    acoustid_id: ["ACOUSTID_ID"]
  }

  @id3 %{
    title: ["TIT2"],
    artist: ["TPE1"],
    artist_sort: ["TSOP"],
    album: ["TALB"],
    album_artist: ["TPE2"],
    album_artist_sort: ["TSO2"],
    date: ["TDRC", "TYER", "TDAT"],
    original_date: ["TDOR"],
    genre: ["TCON"],
    compilation: ["TCMP"],
    track: ["TRCK"],
    disc: ["TPOS"],
    composer: ["TCOM"],
    discsubtitle: ["TSST", "TXXX:DISCSUBTITLE"],
    comment: ["COMM"],
    isrc: ["TSRC"],
    release_mbid: ["TXXX:MusicBrainz Album Id"],
    release_group_mbid: ["TXXX:MusicBrainz Release Group Id"],
    album_artist_mbid: ["TXXX:MusicBrainz Album Artist Id"],
    label: ["TPUB", "TXXX:LABEL"],
    catalog_number: [
      "TXXX:CATALOGNUMBER",
      "TXXX:CATALOG #",
      "TXXX:CATALOG NUMBER",
      "TXXX:CATALOGUENUMBER"
    ],
    barcode: ["TXXX:BARCODE", "TXXX:UPC", "TXXX:EAN"],
    media: ["TMED", "TXXX:MEDIA"],
    country: ["TXXX:MusicBrainz Album Release Country", "TXXX:RELEASECOUNTRY"],
    release_type: ["TXXX:MusicBrainz Album Type"],
    release_status: ["TXXX:MusicBrainz Album Status"],
    language: ["TLAN"],
    script: ["TXXX:SCRIPT"],
    discogs_release_id: ["TXXX:DISCOGS_RELEASE_ID"],
    discogs_master_id: ["TXXX:DISCOGS_MASTER_RELEASE_ID"],
    recording_mbid: ["UFID:http://musicbrainz.org"],
    release_track_mbid: ["TXXX:MusicBrainz Release Track Id"],
    artist_mbid: ["TXXX:MusicBrainz Artist Id"],
    acoustid_id: ["TXXX:Acoustid Id"]
  }

  @mp4 %{
    title: ["©nam"],
    artist: ["©ART"],
    artist_sort: ["soar"],
    album: ["©alb"],
    album_artist: ["aART"],
    album_artist_sort: ["soaa"],
    date: ["©day"],
    original_date: ["----:com.apple.iTunes:ORIGINALDATE"],
    genre: ["©gen"],
    compilation: ["cpil"],
    track: ["trkn"],
    disc: ["disk"],
    composer: ["©wrt"],
    discsubtitle: ["----:com.apple.iTunes:DISCSUBTITLE"],
    comment: ["©cmt"],
    isrc: ["----:com.apple.iTunes:ISRC"],
    release_mbid: ["----:com.apple.iTunes:MusicBrainz Album Id"],
    release_group_mbid: ["----:com.apple.iTunes:MusicBrainz Release Group Id"],
    album_artist_mbid: ["----:com.apple.iTunes:MusicBrainz Album Artist Id"],
    label: ["----:com.apple.iTunes:LABEL"],
    catalog_number: ["----:com.apple.iTunes:CATALOGNUMBER"],
    barcode: ["----:com.apple.iTunes:BARCODE", "----:com.apple.iTunes:UPC"],
    media: ["----:com.apple.iTunes:MEDIA"],
    country: ["----:com.apple.iTunes:MusicBrainz Album Release Country"],
    release_type: ["----:com.apple.iTunes:MusicBrainz Album Type"],
    release_status: ["----:com.apple.iTunes:MusicBrainz Album Status"],
    language: ["----:com.apple.iTunes:LANGUAGE"],
    script: ["----:com.apple.iTunes:SCRIPT"],
    discogs_release_id: ["----:com.apple.iTunes:DISCOGS_RELEASE_ID"],
    discogs_master_id: ["----:com.apple.iTunes:DISCOGS_MASTER_RELEASE_ID"],
    recording_mbid: ["----:com.apple.iTunes:MusicBrainz Track Id"],
    release_track_mbid: ["----:com.apple.iTunes:MusicBrainz Release Track Id"],
    artist_mbid: ["----:com.apple.iTunes:MusicBrainz Artist Id"],
    acoustid_id: ["----:com.apple.iTunes:Acoustid Id"]
  }

  @doc "Every tag key that holds `field` in `tag_format`, the written one first."
  def keys("vorbis", field), do: Map.fetch!(@vorbis, field)
  def keys("id3", field), do: Map.fetch!(@id3, field)
  def keys("mp4", field), do: Map.fetch!(@mp4, field)

  @doc "Whether a tag key (any case) holds one of the editable fields."
  def editable_key?(nil, _key), do: false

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
  def instructions(tag_format, changes, tags \\ %{})

  def instructions(nil, _changes, _tags), do: %{set: %{}, delete: [], notices: []}

  def instructions(tag_format, changes, tags) do
    changes
    |> Enum.reduce(%{set: %{}, delete: [], notices: []}, fn {field, value}, acc ->
      apply_change(acc, tag_format, field, blank(value))
    end)
    |> remove_other_spellings(tag_format, Map.keys(changes), tags)
  end

  # The keys `tags` holds for the changed fields under a spelling other
  # than the one being written, exactly as the file spells them.
  defp remove_other_spellings(acc, tag_format, fields, tags) do
    holds = Enum.flat_map(fields, &keys(tag_format, &1)) |> MapSet.new(&String.downcase/1)
    written = acc.set |> Map.keys() |> MapSet.new(&String.downcase/1)

    others =
      for key <- Map.keys(tags || %{}),
          lower = String.downcase(key),
          MapSet.member?(holds, lower),
          not MapSet.member?(written, lower),
          key not in acc.delete,
          do: key

    %{acc | delete: acc.delete ++ others}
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

  # Picard writes each release type as its own Vorbis value.
  defp apply_change(acc, "vorbis", :release_type, value) when is_binary(value) do
    types = value |> String.split(";") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    put(acc, hd(keys("vorbis", :release_type)), types)
  end

  defp apply_change(acc, "vorbis", :album_artist, value),
    do: %{
      put(acc, "ALBUMARTIST", [value])
      | delete: acc.delete ++ ["ALBUM ARTIST", "ALBUM_ARTIST"]
    }

  defp apply_change(acc, tag_format, :isrc, value) do
    cleaned = value |> String.replace("-", "") |> String.trim() |> String.upcase()
    put(acc, hd(keys(tag_format, :isrc)), [cleaned])
  end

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
