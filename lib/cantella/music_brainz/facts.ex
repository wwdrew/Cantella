defmodule Cantella.MusicBrainz.Facts do
  @moduledoc false
  # What MusicBrainz says of a release, as standard tags hold it.

  @doc false
  # What a link keeps of a MusicBrainz release: its facts, and the Discogs
  # release it names.
  def details(release) do
    %{"facts" => facts(release), "discogs_release_id" => discogs_release_id(release)}
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  @doc false
  # What a MusicBrainz release says of a Release, as standard tags hold
  # it: its first label and catalogue number, barcode, media, country,
  # type, status, and its IDs. Unknown values are left out.
  def facts(release) do
    label_info = List.first(release["label-info"] || []) || %{}
    group = release["release-group"] || %{}

    credited =
      case release["artist-credit"] do
        [%{"artist" => %{"id" => id}}] -> id
        _ -> nil
      end

    %{
      "label" => get_in(label_info, ["label", "name"]),
      "catalog_number" => List.first(catalog_numbers(release)),
      # All of them: a release can hold one per disc or per label.
      "catalog_numbers" => catalog_numbers(release),
      "barcode" => release["barcode"],
      "media" => (release["media"] || []) |> Enum.map(& &1["format"]) |> Enum.find(& &1),
      # Each disc as MusicBrainz lists it: its title and how many tracks.
      "discs" => discs(release),
      "country" => release["country"],
      "date" => release["date"],
      "original_date" => blank(group["first-release-date"]),
      "release_status" => downcase(release["status"]),
      "release_type" => release_type(group),
      "language" => blank(get_in(release, ["text-representation", "language"])),
      "script" => blank(get_in(release, ["text-representation", "script"])),
      "compilation" => if(compilation?(group, release), do: true),
      "release_mbid" => release["id"],
      "release_group_mbid" => group["id"],
      "album_artist_mbid" => credited,
      "album" => release["title"],
      "album_artist" => credit(release["artist-credit"]),
      "album_artist_sort" => sort_credit(release["artist-credit"]),
      "tracks" => tracks(release)
    }
    |> Map.reject(fn {_field, value} -> value in [nil, "", []] end)
  end

  defp discs(release) do
    for medium <- release["media"] || [] do
      %{
        "position" => medium["position"],
        "title" => blank(medium["title"]),
        "format" => blank(medium["format"]),
        "tracks" => medium["track-count"]
      }
      |> Map.reject(fn {_key, value} -> is_nil(value) end)
    end
  end

  defp catalog_numbers(release) do
    for info <- release["label-info"] || [],
        number = info["catalog-number"],
        is_binary(number) and String.downcase(number) != "[none]" and number != "",
        uniq: true,
        do: number
  end

  @track_extras ["composer", "isrc", "artist_sort", "release_track_mbid", "artist_mbid"]

  @doc false
  # Release-level tags Import and AcoustID place write from a matched edition.
  def tag_values(release) do
    facts = facts(release)

    %{
      "album" => facts["album"],
      "album_artist" => facts["album_artist"],
      "album_artist_sort" => facts["album_artist_sort"],
      "date" => facts["date"],
      "original_date" => facts["original_date"],
      "release_type" => facts["release_type"],
      "release_status" => facts["release_status"],
      "language" => facts["language"],
      "script" => facts["script"],
      "label" => facts["label"],
      "catalog_number" => facts["catalog_number"],
      "barcode" => facts["barcode"],
      "media" => facts["media"],
      "country" => facts["country"],
      "release_mbid" => facts["release_mbid"],
      "release_group_mbid" => facts["release_group_mbid"],
      "album_artist_mbid" => facts["album_artist_mbid"],
      "discogs_release_id" => discogs_release_id(release),
      "compilation" => facts["compilation"]
    }
    |> Map.reject(fn {_field, value} -> value in [nil, ""] end)
  end

  @doc false
  # Merge composer / ISRC / sort / track IDs from facts onto Matching.assign tracks.
  def enrich_tracks(assigned, facts) do
    by_place = Map.new(facts["tracks"] || [], &{{&1["disc"], &1["number"]}, &1})

    Enum.map(assigned, fn track ->
      extras = by_place[{track["disc"], track["number"]}] || %{}
      Map.merge(track, Map.take(extras, @track_extras))
    end)
  end

  @doc false
  # Tagging field edits for a matched release + track. Optional `:acoustid_id`.
  def tagging_edits(values, track, opts \\ []) do
    %{
      album: values["album"],
      album_artist: values["album_artist"],
      album_artist_sort: values["album_artist_sort"],
      date: values["date"],
      original_date: values["original_date"],
      release_type: values["release_type"],
      release_status: values["release_status"],
      language: values["language"],
      script: values["script"],
      label: values["label"],
      catalog_number: values["catalog_number"],
      barcode: values["barcode"],
      media: values["media"],
      country: values["country"],
      release_mbid: values["release_mbid"],
      release_group_mbid: values["release_group_mbid"],
      album_artist_mbid: values["album_artist_mbid"],
      discogs_release_id: values["discogs_release_id"],
      compilation: values["compilation"],
      title: track["title"],
      artist: track["artist"],
      artist_sort: track["artist_sort"],
      composer: track["composer"],
      isrc: track["isrc"],
      track: {track["number"], track["track_total"]},
      disc: {track["disc"], track["disc_total"]},
      recording_mbid: track["recording_id"],
      release_track_mbid: track["release_track_mbid"],
      artist_mbid: track["artist_mbid"],
      acoustid_id: opts[:acoustid_id]
    }
    |> Map.reject(fn {_field, value} -> is_nil(value) end)
  end

  # Picard writes primary + secondary types lowercase, joined with "; ".
  defp release_type(group) do
    types =
      [group["primary-type"] | List.wrap(group["secondary-types"])]
      |> Enum.map(&downcase/1)
      |> Enum.reject(&is_nil/1)

    case types do
      [] -> nil
      list -> Enum.join(list, "; ")
    end
  end

  # Picard sets COMPILATION when the release group is a Compilation, or
  # Various Artists is the only credit.
  @various_artists_mbid "89ad4ac3-39f7-470e-963a-56509c546377"

  defp compilation?(group, release) do
    types = [group["primary-type"] | List.wrap(group["secondary-types"])]

    "Compilation" in types or
      match?(
        [%{"artist" => %{"id" => @various_artists_mbid}}],
        release["artist-credit"]
      )
  end

  defp downcase(nil), do: nil
  defp downcase(text) when is_binary(text), do: String.downcase(text)
  defp downcase(_), do: nil

  # An artist credit as a tag gives it: each credited name and its join.
  defp credit(nil), do: nil
  defp credit([]), do: nil

  defp credit(credits),
    do:
      Enum.map_join(
        credits,
        &((&1["name"] || get_in(&1, ["artist", "name"])) <> (&1["joinphrase"] || ""))
      )

  # Sort names as tags hold them: each artist's sort-name and its join.
  defp sort_credit(nil), do: nil
  defp sort_credit([]), do: nil

  defp sort_credit(credits) do
    value =
      Enum.map_join(
        credits,
        &((get_in(&1, ["artist", "sort-name"]) ||
             &1["name"] ||
             get_in(&1, ["artist", "name"]) ||
             "") <> (&1["joinphrase"] || ""))
      )

    if value == "", do: nil, else: value
  end

  # Every track, by disc and number on that disc. Medium titles become
  # discsubtitle (Picard). Composer and ISRC come from the recording
  # (work/artist-rels and isrcs) when the release was fetched with
  # recording-level-rels + work-rels + artist-rels + isrcs.
  defp tracks(release) do
    for medium <- release["media"] || [], track <- medium["tracks"] || [] do
      artists = track["artist-credit"] || release["artist-credit"]
      recording = track["recording"] || %{}

      %{
        "disc" => medium["position"] || 1,
        "number" => track["position"],
        "title" => track["title"],
        "discsubtitle" => blank(medium["title"]),
        "artist" => credit(track["artist-credit"]) || credit(release["artist-credit"]),
        "artist_sort" => sort_credit(artists),
        "composer" => composers(recording),
        "isrc" => first_isrc(recording),
        "duration_ms" => track["length"] || recording["length"],
        "artist_mbid" => get_in(List.first(artists || []) || %{}, ["artist", "id"]),
        "release_track_mbid" => track["id"],
        "recording_mbid" => recording["id"]
      }
      |> Map.reject(fn {_k, v} -> v in [nil, ""] end)
    end
  end

  # Picard: composers named on the work, else on the recording itself.
  defp composers(recording) do
    from_works =
      for %{"type" => type, "work" => work} <- recording["relations"] || [],
          type in ["performance", "recording of"],
          name <- artist_names(work["relations"], "composer"),
          do: name

    names = Enum.uniq(from_works ++ artist_names(recording["relations"], "composer"))

    case names do
      [] -> nil
      list -> Enum.join(list, "; ")
    end
  end

  defp artist_names(relations, type) do
    for %{"type" => ^type, "artist" => %{"name" => name}} <- relations || [],
        name not in [nil, ""],
        do: name
  end

  defp first_isrc(%{"isrcs" => [isrc | _]}) when is_binary(isrc),
    do: isrc |> String.trim() |> String.upcase()

  defp first_isrc(_), do: nil

  defp blank(nil), do: nil
  defp blank(""), do: nil
  defp blank(text) when is_binary(text), do: String.trim(text)

  defp discogs_release_id(release) do
    Enum.find_value(release["relations"] || [], fn
      %{"type" => "discogs", "url" => %{"resource" => url}} ->
        case Regex.run(~r{discogs\.com/release/(\d+)}, url) do
          [_, id] -> id
          nil -> nil
        end

      _ ->
        nil
    end)
  end
end
