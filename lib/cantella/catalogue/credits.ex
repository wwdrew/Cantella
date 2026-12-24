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
  `%{release_id => credited name}` for the Releases whose files carry an
  album artist tag that is a different name from `artist_name`, ignoring
  case, punctuation and a leading "the".
  """
  def other_names(release_ids, artist_name) do
    own = loose(artist_name)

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
      case TagFields.extract(tags).album_artist do
        name when is_binary(name) and name != "" ->
          if loose(name) == own, do: [], else: [{release_id, name}]

        _ ->
          []
      end
    end)
    |> Map.new()
  end

  defp loose(name), do: name |> Names.key() |> ArtistMerge.same_key()
end
