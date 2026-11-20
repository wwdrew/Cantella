defmodule Cantella.Matching do
  @moduledoc """
  Shared file↔edition assignment for Import and catalogue identify: which
  file belongs on which release track, by recording ID then by disc/number
  tags, and which MusicBrainz releases those recordings point at.
  """

  @doc """
  MusicBrainz release ids the files' recordings are on, preferred ids
  first, a few at most. Each file is `%{"releases" => [mbid, ...]}`.
  """
  def preferred_releases(files, preferred \\ []) do
    counted =
      files
      |> Enum.flat_map(&Enum.uniq(&1["releases"] || []))
      |> Enum.frequencies()
      |> Enum.sort_by(fn {_id, count} -> -count end)
      |> Enum.map(&elem(&1, 0))

    Enum.uniq(List.wrap(preferred) ++ counted) |> Enum.take(5)
  end

  @doc """
  Tracks of a MusicBrainz release payload, each with disc, number, title,
  artist, length_ms and recording_id — ready for `assign/2`.
  """
  def tracks(release) do
    media = release["media"] || []

    for medium <- media, track <- medium["tracks"] || [] do
      %{
        "disc" => medium["position"] || 1,
        "disc_total" => length(media),
        "number" => track["position"],
        "track_total" => length(medium["tracks"] || []),
        "title" => track["title"],
        "artist" => credit(track["artist-credit"]) || credit(release["artist-credit"]),
        "length_ms" => track["length"] || get_in(track, ["recording", "length"]),
        "recording_id" => get_in(track, ["recording", "id"])
      }
    end
  end

  @doc """
  Assigns each track a file index (or nil): prefer the file whose
  `recording_id` matches, else an unidentified file whose tags put it on
  that disc and number. Files are maps with `"recording_id"`, `"tags"`,
  and `"duration_ms"`. Each assigned track gains `"file"`, `"by_sound"`
  and `"duration_ms"`.
  """
  def assign(tracks, files) do
    indexed = Enum.with_index(files)

    {assigned, _used} =
      Enum.map_reduce(tracks, MapSet.new(), fn track, used ->
        by_sound =
          Enum.find(indexed, fn {file, i} ->
            not MapSet.member?(used, i) and file["recording_id"] == track["recording_id"]
          end)

        by_tags =
          Enum.find(indexed, fn {file, i} ->
            not MapSet.member?(used, i) and is_nil(file["recording_id"]) and
              file["tags"]["track"] == track["number"] and
              (file["tags"]["disc"] || 1) == track["disc"]
          end)

        case by_sound || by_tags do
          {file, i} ->
            {Map.merge(track, %{
               "file" => i,
               "by_sound" => by_sound != nil,
               "duration_ms" => file["duration_ms"]
             }), MapSet.put(used, i)}

          nil ->
            {Map.put(track, "file", nil), used}
        end
      end)

    assigned
  end

  @doc false
  def credit(nil), do: nil
  def credit([]), do: nil

  def credit(credits),
    do:
      Enum.map_join(
        credits,
        &((&1["name"] || get_in(&1, ["artist", "name"])) <> (&1["joinphrase"] || ""))
      )
end
