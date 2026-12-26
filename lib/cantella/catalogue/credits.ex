defmodule Cantella.Catalogue.Credits do
  @moduledoc """
  The name each Release's files credit as its album artist: the same artist
  can be credited under another name on some albums (Shihad, who were
  Pacifier for one). Read from the files' tags, so nothing is stored.
  """

  import Ecto.Query, only: [from: 2]

  alias Cantella.Repo
  alias Cantella.Catalogue.{ArtistMerge, Names, TagFields, Track}
  alias Cantella.Library.AudioFile

  @doc """
  `%{release_id => credited name}` for the Releases credited to another
  name than `artist_name`, ignoring case, punctuation and a leading "the".
  A Release is credited to the album artist its files name, when that's
  another name; or else to the track artist its files name, when that's
  one of the artist's `aliases` (the files of Shihad's Pacifier name Shihad
  as album artist but Pacifier on every track).
  """
  def other_names(release_ids, artist_name, aliases \\ []) do
    own = loose(artist_name)
    known = MapSet.new(aliases, &loose/1)

    Repo.all(
      from t in Track,
        join: f in AudioFile,
        on: f.track_id == t.id and is_nil(f.missing_since),
        where: t.release_id in ^release_ids,
        distinct: t.release_id,
        order_by: [t.release_id, f.relative_path],
        select: {t.release_id, f.tags}
    )
    |> Enum.flat_map(fn {release_id, tags} ->
      fields = TagFields.extract(tags)

      cond do
        other?(fields.album_artist, own) ->
          [{release_id, fields.album_artist}]

        other?(fields.artist, own) and MapSet.member?(known, loose(fields.artist)) ->
          [{release_id, fields.artist}]

        true ->
          []
      end
    end)
    |> Map.new()
  end

  @doc """
  How many of an artist's albums are credited under one of their other
  names (`other`), as `other_names/3` reads them.
  """
  def count_as(artist_id, artist_name, aliases, other) do
    key = loose(other)

    ids =
      Repo.all(
        from r in Cantella.Catalogue.Release, where: r.artist_id == ^artist_id, select: r.id
      )

    ids
    |> other_names(artist_name, aliases)
    |> Enum.count(fn {_release, name} -> loose(name) == key end)
  end

  defp other?(name, own), do: is_binary(name) and name != "" and loose(name) != own

  @doc """
  A name as compared loosely: case, curly apostrophes and typographic dashes
  (MusicBrainz writes "Jane’s Addiction", tags often "Jane's") and a leading
  The set aside.
  """
  def loose(name) do
    name
    |> Names.key()
    |> String.replace(~r/[\x{2018}\x{2019}\x{02BC}\x{2032}]/u, "'")
    |> String.replace(~r/[\x{2010}\x{2011}\x{2012}\x{2013}]/u, "-")
    |> ArtistMerge.same_key()
  end
end
