defmodule Cantella.MusicBrainz.Albums do
  @moduledoc """
  Linking a Release to its album (a MusicBrainz release group) when its
  edition can't be told. AcoustID found the releases holding all of the
  Release's recordings; if they all belong to one release group, the album
  is known even though the edition isn't.

  The link is `source: "musicbrainz_album"`, and holds only what's true of
  the album however it was released: title, artist, original date, type.
  Label, catalogue number, barcode, country and media belong to one edition,
  so an album link never offers them. It stands aside once an edition is
  linked. Only the database changes.
  """

  import Ecto.Query

  alias Cantella.{ExternalLink, MusicBrainz, Repo}

  @source "musicbrainz_album"
  @album_facts ~w(album album_artist album_artist_sort original_date release_type
                  compilation release_group_mbid album_artist_mbid)

  @doc "The source name album links carry."
  def source, do: @source

  @doc """
  Links the album when every candidate edition (found through the
  Release's recordings) belongs to the same release group. Does nothing
  when an edition is linked, an album is already, or the candidates are
  not all of one album.
  """
  def link_agreed(release, candidates) do
    groups =
      candidates
      |> Enum.filter(& &1[:recordings])
      |> Enum.map(&get_in(&1, [:facts, "release_group_mbid"]))
      |> Enum.uniq()

    with [group] when is_binary(group) <- groups,
         true <- length(Enum.filter(candidates, & &1[:recordings])) == length(candidates),
         nil <- MusicBrainz.linked("release", release.id),
         nil <- linked(release.id) do
      facts = candidates |> hd() |> Map.fetch!(:facts) |> Map.take(@album_facts)

      Repo.insert!(%ExternalLink{
        subject_type: "release",
        subject_id: release.id,
        source: @source,
        external_id: group,
        name: facts["album"],
        status: :linked,
        origin: :matched,
        details: %{"facts" => facts}
      })

      MusicBrainz.broadcast()
    end

    :ok
  end

  @doc "The Release's album link, if it has one."
  def linked(release_id) do
    Repo.one(
      from l in ExternalLink,
        where:
          l.subject_type == "release" and l.subject_id == ^release_id and l.source == @source and
            l.status == :linked
    )
  end
end
