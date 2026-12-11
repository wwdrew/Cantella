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
      facts = candidates |> hd() |> Map.fetch!(:facts) |> album_facts()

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

  @doc "What of a release's facts is true of its album."
  def album_facts(facts), do: Map.take(facts, @album_facts)

  @doc """
  The albums a waiting search's editions belong to, when they are more than
  one and every edition holds the Release's recordings:
  `[%{id, facts, editions}]`. Empty otherwise.
  """
  def choices(nil), do: []

  def choices(%{candidates: candidates}) do
    sound = Enum.filter(candidates, &("recordings" in &1.agrees))

    groups =
      sound
      |> Enum.filter(&(&1.album["release_group_mbid"] not in [nil, ""]))
      |> Enum.group_by(& &1.album["release_group_mbid"])

    if sound != [] and length(sound) == Enum.sum(Enum.map(groups, fn {_, c} -> length(c) end)) and
         map_size(groups) > 1 do
      for {id, editions} <- groups do
        %{id: id, facts: hd(editions).album, editions: length(editions)}
      end
      |> Enum.sort_by(&{&1.facts["original_date"] || "9999", &1.facts["album"] || ""})
    else
      []
    end
  end

  @doc """
  An Editor links the album they chose from `choices/1`. Returns `:ok`,
  or `{:error, :not_found}` when that album isn't one of the choices.
  """
  def choose(release_id, search, group_id, user_id) do
    case Enum.find(choices(search), &(&1.id == group_id)) do
      nil ->
        {:error, :not_found}

      %{facts: facts} ->
        unless linked(release_id) do
          Repo.insert!(%ExternalLink{
            subject_type: "release",
            subject_id: release_id,
            source: @source,
            external_id: group_id,
            name: facts["album"],
            status: :linked,
            origin: :confirmed,
            user_id: user_id,
            details: %{"facts" => facts}
          })
        end

        MusicBrainz.broadcast()
        :ok
    end
  end

  @doc "Removes a Release's album link."
  def unlink(release_id) do
    Repo.delete_all(
      from l in ExternalLink,
        where: l.subject_type == "release" and l.subject_id == ^release_id and l.source == @source
    )

    MusicBrainz.broadcast()
    :ok
  end

  @doc "The album's page on MusicBrainz."
  def url(%{external_id: id}), do: "https://musicbrainz.org/release-group/#{id}"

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
