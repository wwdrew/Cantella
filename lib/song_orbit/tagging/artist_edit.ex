defmodule SongOrbit.Tagging.ArtistEdit do
  @moduledoc """
  Renaming an Artist everywhere it's credited (ADR-0009): only the artist
  and album artist fields that hold exactly that name change, on every
  Release and Copy. Genres, dates and titles are never touched. Joint
  credits such as "Shining feat. Ihsahn" are separate Artists, so they're
  left alone, and the preview names them.
  """

  import Ecto.Query

  alias SongOrbit.{Authorization, Catalogue, Repo, Tagging}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Catalogue.{Artist, Release, Track}
  alias SongOrbit.Library.AudioFile

  @doc "What renaming `artist` to `name` would do, to preview before `create/3`."
  def plan(%Scope{} = scope, %Artist{} = artist, name) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      name = String.trim(name || "")

      if name == "" or name == artist.name do
        {:error, :unchanged}
      else
        entries =
          for file <- credited_files(artist),
              current = Tagging.file_values(file),
              changes = renamed(current, artist, name),
              changes != %{},
              do: Tagging.build_entry(file, current, changes)

        joint = joint_credits(artist)

        notices =
          if joint == [],
            do: [],
            else: [
              "Joint credits are separate Artists and stay as they are: " <>
                Enum.join(joint, ", ")
            ]

        plan = Tagging.split_writable(Enum.sort_by(entries, & &1.file.relative_path))
        {:ok, Map.merge(plan, %{name: name, unchanged: 0, notices: plan.notices ++ notices})}
      end
    end
  end

  @doc "Records an approved rename as a Tag Change and queues writing it."
  def create(%Scope{} = scope, %Artist{} = artist, plan) do
    Tagging.record_change(scope, plan,
      kind: :artist_edit,
      summary: "Artist renamed: #{artist.name} → #{plan.name}",
      artist_id: artist.id,
      details: %{"name" => plan.name},
      label: artist.name
    )
  end

  # Present files where the Artist is the track artist or the album artist.
  defp credited_files(artist) do
    Repo.all(
      from f in AudioFile,
        join: t in Track,
        on: f.track_id == t.id,
        join: r in Release,
        on: t.release_id == r.id,
        where:
          is_nil(f.missing_since) and (t.artist_id == ^artist.id or r.artist_id == ^artist.id),
        distinct: true,
        preload: :storage_root
    )
  end

  defp renamed(current, artist, name) do
    for field <- [:artist, :album_artist],
        current[field] && Catalogue.key(current[field]) == artist.name_key,
        into: %{},
        do: {field, name}
  end

  # Other Artists whose names contain this one, like "Shining feat. Ihsahn".
  defp joint_credits(artist) do
    pattern = "%" <> String.replace(artist.name_key, ~w(\\ % _), &("\\" <> &1)) <> "%"

    Repo.all(
      from a in Artist,
        where: a.id != ^artist.id and like(a.name_key, ^pattern),
        order_by: a.name,
        select: a.name
    )
  end
end
