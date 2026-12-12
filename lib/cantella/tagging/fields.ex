defmodule Cantella.Tagging.Fields do
  @moduledoc false
  # Field names, labels, display, and values read from Audio Files.

  alias Cantella.Catalogue.TagFields
  alias Cantella.Library.AudioFile
  alias Cantella.Tagging.Pending

  @release_fields [
                    :album,
                    :album_artist,
                    :album_artist_sort,
                    :date,
                    :original_date,
                    :genre,
                    :compilation,
                    :comment,
                    :release_type,
                    :release_status,
                    :language,
                    :script,
                    :grouping
                  ] ++ TagFields.edition_fields()
  @track_fields [:title, :artist, :artist_sort, :composer, :discsubtitle, :isrc, :track, :disc]
  # The release-level MusicBrainz IDs: not edited by hand, but a move
  # brings them into line with the Release the files join.
  @id_fields [
    :release_mbid,
    :release_group_mbid,
    :album_artist_mbid,
    :discogs_release_id,
    :discogs_master_id
  ]
  # A Track's own IDs: never edited by hand, only accepted as Suggested values.
  @track_id_fields [:recording_mbid, :release_track_mbid, :artist_mbid, :acoustid_id]

  def release_fields, do: @release_fields
  def track_fields, do: @track_fields
  def id_fields, do: @id_fields
  def track_id_fields, do: @track_id_fields

  @doc "Every field, in the order they're shown."
  def fields, do: @release_fields ++ @track_fields ++ @id_fields ++ @track_id_fields

  @labels %{
    album: "title",
    album_artist: "album artist",
    album_artist_sort: "album artist sort",
    date: "release date",
    original_date: "original date",
    genre: "genre",
    compilation: "compilation",
    release_type: "release type",
    release_status: "release status",
    language: "language",
    script: "script",
    grouping: "grouping",
    title: "track title",
    artist: "track artist",
    artist_sort: "artist sort",
    composer: "composer",
    discsubtitle: "disc subtitle",
    comment: "comment",
    isrc: "ISRC",
    track: "track number",
    disc: "disc number",
    release_mbid: "MusicBrainz album ID",
    release_group_mbid: "MusicBrainz release group ID",
    album_artist_mbid: "MusicBrainz album artist ID",
    discogs_release_id: "Discogs release ID",
    discogs_master_id: "Discogs Master ID",
    recording_mbid: "MusicBrainz recording ID",
    release_track_mbid: "MusicBrainz release track ID",
    artist_mbid: "MusicBrainz artist ID",
    acoustid_id: "AcoustID ID",
    label: "label",
    catalog_number: "catalogue number",
    barcode: "barcode",
    media: "media",
    country: "country",
    front_cover: "front cover"
  }

  def label(field) when is_atom(field), do: Map.fetch!(@labels, field)

  # As stored: a field's name, or a tag key as the file names it (a Copy
  # update), shown as it is.
  def label(field) when is_binary(field) do
    case Enum.find(Map.keys(@labels), &(Atom.to_string(&1) == field)) do
      nil -> field
      atom -> label(atom)
    end
  end

  @doc """
  The editable field values of an Audio File: its tags, with any Tag
  Changes it doesn't have yet applied.
  """
  def file_values(%AudioFile{tags: tags} = file),
    do:
      (tags || %{})
      |> TagFields.extract()
      |> TagFields.apply_edits(Pending.edits(file.id))
      |> values()

  @doc "The editable field values in an Audio File's tags alone, as they are on disk."
  def tag_values(%AudioFile{tags: tags}), do: (tags || %{}) |> TagFields.extract() |> values()

  defp values(f) do
    %{
      album: f.album,
      album_artist: f.album_artist,
      album_artist_sort: f.album_artist_sort,
      date: f.date,
      original_date: f.original_date,
      genre: f.genre,
      compilation: f.compilation,
      release_type: f.release_type,
      release_status: f.release_status,
      language: f.language,
      script: f.script,
      grouping: f.grouping,
      title: f.title,
      artist: f.artist,
      artist_sort: f.artist_sort,
      composer: f.composer,
      discsubtitle: f.discsubtitle,
      comment: f.comment,
      isrc: f.isrc,
      track: {f.track_number, f.track_total},
      disc: {f.disc_number, f.disc_total},
      release_mbid: f.release_mbid,
      release_group_mbid: f.release_group_mbid,
      album_artist_mbid: f.album_artist_mbid,
      discogs_release_id: f.discogs_release_id,
      discogs_master_id: f.discogs_master_id,
      recording_mbid: f.recording_mbid,
      release_track_mbid: f.release_track_mbid,
      artist_mbid: f.artist_mbid,
      acoustid_id: f.acoustid_id
    }
    |> Map.merge(Map.take(f, TagFields.edition_fields()))
  end

  @doc "A field value as shown to people."
  def shown(_field, nil), do: nil
  def shown(:genre, []), do: nil
  def shown(:genre, genres), do: Enum.join(genres, ", ")
  def shown(:compilation, true), do: "Yes"
  def shown(:compilation, false), do: "No"
  def shown(field, {nil, _}) when field in [:track, :disc], do: nil
  def shown(field, {n, nil}) when field in [:track, :disc], do: "#{n}"
  def shown(field, {n, total}) when field in [:track, :disc], do: "#{n} of #{total}"
  def shown(_field, value), do: to_string(value)

  @doc "Whether two field values are the same, ignoring blanks and spacing."
  def same_value?(a, b), do: normal(a) == normal(b)

  defp normal(value) when is_binary(value), do: String.trim(value) |> blank()

  defp normal(value) when is_list(value),
    do: value |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) |> blank()

  defp normal(value), do: value

  defp blank(value) when value in ["", []], do: nil
  defp blank(value), do: value
end
