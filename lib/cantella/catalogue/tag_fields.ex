defmodule Cantella.Catalogue.TagFields do
  @moduledoc """
  Reads the catalogue's fields from an Audio File's tags, whatever the tag
  format. Tags are stored as mutagen reports them (Vorbis comment names,
  ID3 frame ids, MP4 atoms), so each field lists where each format keeps it.
  Keys are compared case-insensitively.
  """

  @keys %{
    title: ["title", "tit2", "©nam"],
    artist: ["artist", "tpe1", "©art"],
    album_artist: ["albumartist", "album artist", "album_artist", "tpe2", "aart"],
    album: ["album", "talb", "©alb"],
    track: ["tracknumber", "track", "trck", "trkn"],
    track_total: ["tracktotal", "totaltracks"],
    disc: ["discnumber", "disc", "tpos", "disk"],
    disc_total: ["disctotal", "totaldiscs"],
    date: ["date", "tdrc", "tyer", "©day", "year", "releasedate"],
    original_date: ["originaldate", "tdor", "----:com.apple.itunes:originaldate", "originalyear"],
    genre: ["genre", "tcon", "©gen"],
    compilation: ["compilation", "tcmp", "cpil"],
    artist_sort: ["artistsort", "tsop", "soar"],
    album_artist_sort: ["albumartistsort", "tso2", "soaa"],
    composer: ["composer", "tcom", "©wrt"],
    discsubtitle: [
      "discsubtitle",
      "setsubtitle",
      "tsst",
      "txxx:discsubtitle",
      "----:com.apple.itunes:discsubtitle"
    ],
    comment: [
      "comment",
      "description",
      "comm",
      "comm::eng",
      "comm::xxx",
      "©cmt"
    ],
    isrc: ["isrc", "tsrc", "----:com.apple.itunes:isrc"],
    acoustid_id: ["acoustid_id", "txxx:acoustid id", "----:com.apple.itunes:acoustid id"],
    recording_mbid: [
      "musicbrainz_trackid",
      "ufid:http://musicbrainz.org",
      "----:com.apple.itunes:musicbrainz track id"
    ],
    release_track_mbid: [
      "musicbrainz_releasetrackid",
      "txxx:musicbrainz release track id",
      "----:com.apple.itunes:musicbrainz release track id"
    ],
    release_mbid: [
      "musicbrainz_albumid",
      "txxx:musicbrainz album id",
      "----:com.apple.itunes:musicbrainz album id"
    ],
    artist_mbid: [
      "musicbrainz_artistid",
      "txxx:musicbrainz artist id",
      "----:com.apple.itunes:musicbrainz artist id"
    ],
    release_group_mbid: [
      "musicbrainz_releasegroupid",
      "txxx:musicbrainz release group id",
      "----:com.apple.itunes:musicbrainz release group id"
    ],
    album_artist_mbid: [
      "musicbrainz_albumartistid",
      "txxx:musicbrainz album artist id",
      "----:com.apple.itunes:musicbrainz album artist id"
    ],
    # Edition details: Picard's names first, then other spellings in use.
    label: [
      "label",
      "organization",
      "publisher",
      "tpub",
      "txxx:label",
      "----:com.apple.itunes:label"
    ],
    catalog_number: [
      "catalognumber",
      "catalog #",
      "catalogue #",
      "cataloguenumber",
      "catalog number",
      "catalogue number",
      "catno",
      "txxx:catalognumber",
      "txxx:catalog #",
      "txxx:catalog number",
      "txxx:cataloguenumber",
      "----:com.apple.itunes:catalognumber"
    ],
    barcode: [
      "barcode",
      "upc",
      "ean",
      "txxx:barcode",
      "txxx:upc",
      "txxx:ean",
      "----:com.apple.itunes:barcode",
      "----:com.apple.itunes:upc"
    ],
    media: ["media", "sourcemedia", "tmed", "txxx:media", "----:com.apple.itunes:media"],
    country: [
      "releasecountry",
      "txxx:musicbrainz album release country",
      "txxx:releasecountry",
      "----:com.apple.itunes:musicbrainz album release country"
    ],
    release_type: [
      "releasetype",
      "musicbrainz_albumtype",
      "txxx:musicbrainz album type",
      "----:com.apple.itunes:musicbrainz album type"
    ],
    release_status: [
      "releasestatus",
      "musicbrainz_albumstatus",
      "txxx:musicbrainz album status",
      "----:com.apple.itunes:musicbrainz album status"
    ],
    language: ["language", "tlan", "----:com.apple.itunes:language"],
    script: ["script", "txxx:script", "----:com.apple.itunes:script"],
    grouping: [
      "grouping",
      "tit1",
      "grp1",
      "txxx:grouping",
      "©grp",
      "----:com.apple.itunes:grouping"
    ],
    discogs_master_id: [
      "discogs_master_release_id",
      "txxx:discogs_master_release_id",
      "----:com.apple.itunes:discogs_master_release_id"
    ]
  }

  @edition_fields [:label, :catalog_number, :barcode, :media, :country]

  @type t :: %{
          title: String.t() | nil,
          artist: String.t() | nil,
          album_artist: String.t() | nil,
          album: String.t() | nil,
          track_number: pos_integer() | nil,
          track_total: pos_integer() | nil,
          disc_number: pos_integer(),
          disc_total: pos_integer() | nil,
          date: String.t() | nil,
          year: integer() | nil,
          original_date: String.t() | nil,
          genre: [String.t()],
          compilation: boolean(),
          artist_sort: String.t() | nil,
          album_artist_sort: String.t() | nil,
          composer: String.t() | nil,
          discsubtitle: String.t() | nil,
          comment: String.t() | nil,
          isrc: String.t() | nil,
          recording_mbid: String.t() | nil,
          release_track_mbid: String.t() | nil,
          release_mbid: String.t() | nil,
          release_group_mbid: String.t() | nil,
          artist_mbid: String.t() | nil,
          album_artist_mbid: String.t() | nil,
          label: String.t() | nil,
          catalog_number: String.t() | nil,
          barcode: String.t() | nil,
          media: String.t() | nil,
          country: String.t() | nil,
          release_type: String.t() | nil,
          release_status: String.t() | nil,
          language: String.t() | nil,
          script: String.t() | nil,
          grouping: String.t() | nil,
          discogs_master_id: String.t() | nil,
          discogs_release_id: String.t() | nil,
          acoustid_id: String.t() | nil
        }

  @doc """
  Whether `tags` carry a disc number at all. `extract/1` reads a missing one as
  disc 1, so this is how to tell "disc 1" from "no disc tag".
  """
  @spec disc_tag?(map() | nil) :: boolean()
  def disc_tag?(tags) do
    tags = lower_keys(tags || %{})
    first(tags, Map.fetch!(@keys, :disc)) != nil
  end

  @doc "The catalogue fields in `tags`. Missing or unparseable values are nil."
  @spec extract(map()) :: t
  def extract(tags) do
    tags = lower_keys(tags)
    get = fn field -> first(tags, Map.fetch!(@keys, field)) end

    {track, track_of} = number_pair(get.(:track))
    {disc, disc_of} = number_pair(get.(:disc))
    date = date(get.(:date))

    %{
      title: get.(:title),
      artist: get.(:artist),
      album_artist: get.(:album_artist),
      album: get.(:album),
      track_number: track,
      track_total: number(get.(:track_total)) || track_of,
      disc_number: disc || 1,
      disc_total: number(get.(:disc_total)) || disc_of,
      date: date,
      year: year(date),
      original_date: date(get.(:original_date)),
      genre: genres(tags),
      compilation: get.(:compilation) in ["1", "true", "yes"],
      artist_sort: get.(:artist_sort),
      album_artist_sort: get.(:album_artist_sort),
      composer: get.(:composer),
      discsubtitle: get.(:discsubtitle),
      comment: get.(:comment),
      isrc: isrc(get.(:isrc)),
      recording_mbid: mbid(get.(:recording_mbid)),
      release_track_mbid: mbid(get.(:release_track_mbid)),
      release_mbid: mbid(get.(:release_mbid)),
      release_group_mbid: mbid(get.(:release_group_mbid)),
      artist_mbid: mbid(get.(:artist_mbid)),
      album_artist_mbid: mbid(get.(:album_artist_mbid)),
      release_type: joined(tags, :release_type),
      release_status: given(get.(:release_status)),
      language: given(get.(:language)),
      script: given(get.(:script)),
      grouping: get.(:grouping)
    }
    |> Map.merge(Map.new(@edition_fields, &{&1, given(get.(&1))}))
    |> Map.put(:discogs_master_id, plain_number([get.(:discogs_master_id)]))
    |> Map.put(:discogs_release_id, discogs_id(tags))
    |> Map.put(:acoustid_id, mbid(get.(:acoustid_id)))
  end

  @doc "The fields that tell one edition of a Release from another."
  def edition_fields, do: @edition_fields

  # Placeholders such as "[None]" or "N/A" mean the tag says nothing.
  defp given(nil), do: nil

  # The first byte rules out almost every value without running the pattern.
  defp given(<<first, _::binary>> = value) when first in ~c"[nNuU-" do
    if Regex.match?(~r/^\[?\s*(none|n\/?a|unknown|-+)\s*\]?$/i, value), do: nil, else: value
  end

  defp given(value), do: value

  # Every genre from the first key that has any. A "; "-joined value (how
  # MP4 holds several) counts as several.
  defp genres(tags) do
    @keys.genre
    |> Enum.find_value([], fn key -> tags[key] end)
    |> Enum.flat_map(&String.split(&1, ";"))
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  # Picard may write several RELEASETYPE values (Album + Live); join as
  # one "; "-separated string for editing and Suggestions.
  defp joined(tags, field) do
    case @keys
         |> Map.fetch!(field)
         |> Enum.find_value([], &tags[&1])
         |> Enum.flat_map(&String.split(&1, ";"))
         |> Enum.map(&String.trim/1)
         |> Enum.reject(&(&1 == "")) do
      [] -> nil
      parts -> Enum.join(parts, "; ")
    end
  end

  @discogs_id_keys [
    "discogs_release_id",
    "txxx:discogs_release_id",
    "----:com.apple.itunes:discogs_release_id",
    "discogs",
    "txxx:discogs",
    "----:com.apple.itunes:discogs"
  ]

  @doc """
  The Discogs release ID the tags give: a plain number in DISCOGS_RELEASE_ID
  or DISCOGS, or a discogs.com release link in any URL tag (ID3 W*** frames,
  or tags named like URL_DISCOGS_RELEASE_SITE). Free text, such as
  Notes_Discogs, doesn't count.
  """
  @spec discogs_release_id(map()) :: String.t() | nil
  def discogs_release_id(tags), do: tags |> lower_keys() |> discogs_id()

  # Every name looked up is ASCII (or has no capitals), so the faster
  # ASCII-only lowercasing finds them all.
  defp lower_keys(tags), do: Map.new(tags, fn {k, v} -> {String.downcase(k, :ascii), v} end)

  defp discogs_id(tags) do
    with nil <- Enum.find_value(@discogs_id_keys, &plain_number(tags[&1])) do
      Enum.find_value(tags, fn {key, values} ->
        if url_key?(key), do: Enum.find_value(List.wrap(values), &discogs_release_link/1)
      end)
    end
  end

  defp plain_number([value | _]) when is_binary(value) do
    value = String.trim(value)
    if Regex.match?(~r/^0*[1-9]\d*$/, value), do: String.trim_leading(value, "0")
  end

  defp plain_number(_), do: nil

  # An ID3 URL frame (WOAR, WXXX:…), or a tag with URL in its name.
  defp url_key?(<<?w, a, b, c, rest::binary>> = key) do
    (frame_char?(a) and frame_char?(b) and frame_char?(c) and frame_end?(rest)) or
      String.contains?(key, "url")
  end

  defp url_key?(key), do: String.contains?(key, "url")

  defp frame_char?(c), do: c in ?a..?z or c in ?0..?9
  defp frame_end?(rest), do: rest == "" or match?(":" <> _, rest)

  defp discogs_release_link(value) when is_binary(value) do
    case Regex.run(~r{discogs\.com/(?:[^/\s]+/)*release/(\d+)}, value) do
      [_, id] -> id
      nil -> nil
    end
  end

  defp discogs_release_link(_), do: nil

  @doc """
  `fields` with edits applied, as Tag Changes name them (`:album`,
  `:track` as `{number, total}`, …), e.g. edits not yet written to a file.
  """
  def apply_edits(fields, edits) do
    Enum.reduce(edits, fields, fn
      {:track, {n, total}}, acc -> %{acc | track_number: n, track_total: total}
      {:disc, {n, total}}, acc -> %{acc | disc_number: n || 1, disc_total: total}
      {:date, value}, acc -> %{acc | date: date(blank(value)), year: year(date(blank(value)))}
      {:original_date, value}, acc -> %{acc | original_date: date(blank(value))}
      {:genre, genres}, acc -> %{acc | genre: genres || []}
      {:compilation, value}, acc -> %{acc | compilation: value == true}
      {field, value}, acc -> Map.put(acc, field, blank(value))
    end)
  end

  defp blank(value) when value in [nil, ""], do: nil
  defp blank(value) when is_binary(value), do: String.trim(value)
  defp blank(value), do: value

  defp first(tags, keys) do
    Enum.find_value(keys, fn key ->
      with [value | _] <- tags[key], value = String.trim(value), true <- value != "" do
        value
      else
        _ -> nil
      end
    end)
  end

  # "3", "03", "3/12" (ID3, and MP4 as the tag reader formats it).
  defp number_pair(nil), do: {nil, nil}

  defp number_pair(value) do
    case String.split(value, "/", parts: 2) do
      [n, of] -> {number(n), number(of)}
      [n] -> {number(n), nil}
    end
  end

  defp number(nil), do: nil

  defp number(value) do
    case Integer.parse(String.trim(value)) do
      {n, _} when n > 0 -> n
      _ -> nil
    end
  end

  # "2006.12.14" and "2006/12/14" become "2006-12-14"; anything else is kept.
  defp date(nil), do: nil

  defp date(<<y1, y2, y3, y4, s1, m1, m2, s2, d1, d2, _::binary>>)
       when y1 in ?0..?9 and y2 in ?0..?9 and y3 in ?0..?9 and y4 in ?0..?9 and
              s1 in ~c"./-" and m1 in ?0..?9 and m2 in ?0..?9 and s2 in ~c"./-" and
              d1 in ?0..?9 and d2 in ?0..?9 do
    <<y1, y2, y3, y4, ?-, m1, m2, ?-, d1, d2>>
  end

  defp date(value), do: value

  defp year(nil), do: nil

  defp year(date) do
    case Regex.run(~r/\b(\d{4})\b/, date) do
      [_, y] -> String.to_integer(y)
      nil -> nil
    end
  end

  @uuid ~r/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/

  defp mbid(nil), do: nil

  defp mbid(value) when byte_size(value) == 36 do
    value = String.downcase(value, :ascii)
    if Regex.match?(@uuid, value), do: value
  end

  defp mbid(_), do: nil

  # CC-XXX-YY-NNNNN without hyphens; other tools leave dashes in.
  defp isrc(nil), do: nil

  defp isrc(value) do
    cleaned = value |> String.replace("-", "") |> String.trim() |> String.upcase()
    if Regex.match?(~r/^[A-Z]{2}[A-Z0-9]{3}\d{7}$/, cleaned), do: cleaned
  end
end
