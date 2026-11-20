defmodule Cantella.Discogs.Facts do
  @moduledoc false
  # Discogs release payloads as standard catalogue/tag fields.

  @doc false
  # What a Discogs release says of a Release, as standard tags hold it:
  # its first label and catalogue number, barcode, media, country code,
  # Master, title, credited artist, date, genres (styles, else genres)
  # and tracklist. Unknown values are left out.
  def facts(release) do
    label = List.first(release["labels"] || []) || %{}

    barcode =
      for(
        %{"type" => "Barcode", "value" => value} <- release["identifiers"] || [],
        digits = String.replace(value, ~r/\D/, ""),
        String.length(digits) in 8..14,
        do: digits
      )
      |> List.first()

    %{
      "label" => label["name"] && String.replace(label["name"], ~r/\s*\(\d+\)$/, ""),
      "catalog_number" =>
        if(String.downcase(label["catno"] || "none") != "none", do: label["catno"]),
      "barcode" => barcode,
      "media" => media_tag(List.first(release["formats"] || [])),
      "country" => Cantella.Countries.code(release["country"]),
      "master_id" => if(release["master_id"] not in [nil, 0], do: "#{release["master_id"]}"),
      "album" => release["title"],
      "album_artist" => credit(release["artists"]),
      "date" => date(release["released"]),
      "genre" => genres(release),
      "compilation" => if(compilation?(release), do: true),
      "tracks" => tracklist(release["tracklist"], credit(release["artists"]))
    }
    |> Map.reject(fn {_field, value} -> value in [nil, "", []] end)
  end

  # Styles are the useful Discogs genre tags; genres alone when styles lack.
  defp genres(release) do
    styles = Enum.reject(List.wrap(release["styles"]), &(&1 in [nil, ""]))
    broad = Enum.reject(List.wrap(release["genres"]), &(&1 in [nil, ""]))

    case {styles, broad} do
      {[], []} -> nil
      {[], genres} -> genres
      {styles, _} -> styles
    end
  end

  # Discogs marks compilations in format descriptions, or Various as artist.
  defp compilation?(release) do
    formats =
      Enum.flat_map(release["formats"] || [], &((&1["descriptions"] || []) ++ [&1["name"]]))

    "Compilation" in formats or
      match?([%{"name" => "Various" <> _}], release["artists"])
  end

  @doc false
  # Discogs credits as a tag gives them: "Shining (2)" is "Shining", an
  # artist name variation stands, and joins ("&", ",") sit between.
  def credit(nil), do: nil
  def credit([]), do: nil

  def credit(artists) do
    artists
    |> Enum.map_join(fn artist ->
      name =
        if artist["anv"] in [nil, ""],
          do: String.replace(artist["name"] || "", ~r/\s*\(\d+\)$/, ""),
          else: artist["anv"]

      name <>
        case artist["join"] do
          join when join in [nil, ""] -> ""
          "," -> ", "
          join -> " #{join} "
        end
    end)
    |> String.trim()
  end

  # "2010-01-18", "2010-01-00" or "2010".
  defp date(nil), do: nil

  defp date(released) do
    case String.replace(released, ~r/(-00)+$/, "") do
      "" -> nil
      "0" -> nil
      date -> date
    end
  end

  @doc false
  # The tracks in order, each with its disc and number on that disc: a
  # position of "2-3" is disc 2, and vinyl sides ("A1", "B2") count on.
  def tracklist(nil, _artist), do: []

  def tracklist(tracklist, artist) do
    tracklist
    |> Enum.filter(&(&1["type_"] in [nil, "track"]))
    |> Enum.map(fn track ->
      disc =
        case Regex.run(~r/^(?:CD|DVD)?(\d+)[-.]\d+$/i, track["position"] || "") do
          [_, disc] -> String.to_integer(disc)
          nil -> 1
        end

      {disc, track}
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort()
    |> Enum.flat_map(fn {disc, tracks} ->
      tracks
      |> Enum.with_index(1)
      |> Enum.map(fn {track, number} ->
        %{
          "disc" => disc,
          "number" => number,
          "title" => track["title"],
          "artist" => credit(track["artists"]) || artist,
          "composer" => composers(track["extraartists"]),
          "duration_ms" => duration_ms(track["duration"])
        }
        |> Map.reject(fn {_k, v} -> is_nil(v) end)
      end)
    end)
  end

  # Picard maps Discogs "Composed By" / "Written-By" (and kin) to COMPOSER.
  defp composers(nil), do: nil

  defp composers(extraartists) do
    names =
      for %{"role" => role, "name" => name} <- extraartists,
          composer_role?(role),
          cleaned = String.replace(name || "", ~r/\s*\(\d+\)$/, ""),
          cleaned != "",
          do: cleaned

    case Enum.uniq(names) do
      [] -> nil
      list -> Enum.join(list, "; ")
    end
  end

  defp composer_role?(role) when is_binary(role) do
    down = String.downcase(role)
    String.contains?(down, "compos") or String.contains?(down, "written")
  end

  defp composer_role?(_), do: false

  # Discogs durations are "3:45" or "1:02:03".
  defp duration_ms(nil), do: nil
  defp duration_ms(""), do: nil

  defp duration_ms(text) when is_binary(text) do
    parts = text |> String.trim() |> String.split(":") |> Enum.map(&Integer.parse/1)

    case parts do
      [{m, ""}, {s, ""}] when m >= 0 and s >= 0 ->
        m * 60_000 + s * 1000

      [{h, ""}, {m, ""}, {s, ""}] when h >= 0 and m >= 0 and s >= 0 ->
        h * 3_600_000 + m * 60_000 + s * 1000

      _ ->
        nil
    end
  end

  defp duration_ms(_), do: nil

  # Discogs format names as Picard writes MEDIA.
  defp media_tag(%{"name" => "File"}), do: "Digital Media"
  defp media_tag(%{"name" => "CDr"}), do: "CD-R"
  defp media_tag(%{"name" => name}) when is_binary(name), do: name
  defp media_tag(_format), do: nil
end
