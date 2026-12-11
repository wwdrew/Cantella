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
  Links the album when every candidate edition belongs to the same release
  group and at least one of them is a likely match. Does nothing when an
  edition is linked, an album is already, or the candidates are of more
  than one album (an Editor chooses then, see `choices/1`).
  """
  def link_agreed(release, candidates) do
    groups = candidates |> Enum.map(&get_in(&1, [:facts, "release_group_mbid"])) |> Enum.uniq()

    with [group] when is_binary(group) <- groups,
         true <- Enum.any?(candidates, &likely?/1),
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

  defp likely?(candidate) do
    candidate[:recordings] == true or
      Cantella.Editions.match_level(Cantella.Editions.score(candidate) || 0) != :unlikely
  end

  @doc "What of a release's facts is true of its album."
  def album_facts(facts), do: Map.take(facts, @album_facts)

  @doc """
  The albums a waiting search's editions belong to, best first:
  `[%{id, facts, editions, score}]`. An album counts when one of its
  editions is a possible match or better; editions that fit nothing, such
  as a cassette or a regional pressing of another album, don't make an
  album of their own. Empty once an Editor has said None of these.
  """
  def choices(nil), do: []
  def choices(%{dismissed_at: %DateTime{}}), do: []

  def choices(%{candidates: candidates}) do
    candidates
    |> Enum.filter(&(&1.album["release_group_mbid"] not in [nil, ""]))
    |> Enum.group_by(& &1.album["release_group_mbid"])
    |> Enum.map(fn {id, editions} ->
      score = editions |> Enum.map(&(Cantella.Editions.score(&1) || 0)) |> Enum.max()
      %{id: id, facts: hd(editions).album, editions: length(editions), score: score}
    end)
    |> Enum.reject(&(&1.score < 50))
    |> Enum.sort_by(&{-&1.score, &1.facts["original_date"] || "9999", &1.facts["album"] || ""})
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

  @doc """
  When an edition link goes, the album it belongs to stays: links the album
  from the edition's own facts (its release group). Does nothing when the
  edition doesn't say which album, or an album is already linked.
  """
  def keep_album(%ExternalLink{details: details}, release_id, user_id) do
    facts = album_facts(get_in(details, ["facts"]) || %{})
    group = facts["release_group_mbid"]

    if is_binary(group) and group != "" and is_nil(linked(release_id)) do
      Repo.insert!(%ExternalLink{
        subject_type: "release",
        subject_id: release_id,
        source: @source,
        external_id: group,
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
