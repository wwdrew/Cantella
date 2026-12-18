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

  alias Cantella.{Authorization, ExternalLink, MusicBrainz, Repo}
  alias Cantella.Accounts.Scope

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
    cond do
      MusicBrainz.linked("release", release.id) ->
        :ok

      link = linked(release.id) ->
        refresh_tracks(link, release, candidates)

      true ->
        groups =
          candidates |> Enum.map(&group_of/1) |> Enum.uniq()

        with [group] when is_binary(group) <- groups,
             true <- Enum.any?(candidates, &likely?/1) do
          facts = candidates |> hd() |> album_of() |> with_tracks(release, group, candidates)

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
  end

  # An album has no tracklist of its own, but the editions found for the
  # Release's recordings do, and editions of one album number their tracks
  # alike. The best-scoring one with as many tracks as the Release has
  # supplies them, so track numbers and titles can be suggested.
  defp with_tracks(facts, release, group, candidates) do
    case tracks_from(release, group, candidates) do
      nil -> facts
      tracks -> Map.put(facts, "tracks", tracks)
    end
  end

  defp tracks_from(release, group, candidates) do
    wanted = Cantella.Editions.ours(Repo.preload(release, :artist)).tracks

    candidates
    |> Enum.filter(&(group_of(&1) == group))
    |> Enum.map(&{Map.get(&1, :tracklist), Cantella.Editions.score(&1) || 0})
    |> Enum.filter(fn {tracks, _} -> is_list(tracks) and length(tracks) == wanted end)
    |> Enum.sort_by(&(-elem(&1, 1)))
    |> case do
      [{tracks, _} | _] -> tracks
      [] -> nil
    end
  end

  # Fills in the tracklist of an album linked before it had one.
  defp refresh_tracks(%ExternalLink{details: details} = link, release, candidates) do
    facts = details["facts"] || %{}

    with false <- Map.has_key?(facts, "tracks"),
         tracks when is_list(tracks) <- tracks_from(release, link.external_id, candidates) do
      link
      |> Ecto.Changeset.change(
        details: Map.put(details, "facts", Map.put(facts, "tracks", tracks))
      )
      |> Repo.update!()

      MusicBrainz.broadcast()
    end

    :ok
  end

  defp group_of(candidate) do
    case Map.get(candidate, :facts) do
      %{} = facts -> facts["release_group_mbid"]
      _ -> Map.get(candidate, :album, %{})["release_group_mbid"]
    end
  end

  defp album_of(candidate) do
    case Map.get(candidate, :facts) do
      %{} = facts -> album_facts(facts)
      _ -> Map.get(candidate, :album, %{})
    end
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
  `{:error, :not_found}` when that album isn't one of the choices, or
  `{:error, :unauthorized}`.
  """
  def choose(%Scope{} = scope, release_id, search, group_id) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      do_choose(release_id, search, group_id, scope.user.id)
    end
  end

  defp do_choose(release_id, search, group_id, user_id) do
    case Enum.find(choices(search), &(&1.id == group_id)) do
      nil ->
        {:error, :not_found}

      %{facts: facts, id: _} ->
        facts =
          with_tracks(
            facts,
            Repo.get!(Cantella.Catalogue.Release, release_id),
            group_id,
            search.candidates
          )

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
  def keep_album(%Scope{} = scope, %ExternalLink{details: details}, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      keep_album!(details, release_id, scope.user.id)
    end
  end

  defp keep_album!(details, release_id, user_id) do
    edition = get_in(details, ["facts"]) || %{}
    facts = edition |> album_facts() |> keep_tracks(edition)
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

  defp keep_tracks(facts, %{"tracks" => [_ | _] = tracks}), do: Map.put(facts, "tracks", tracks)
  defp keep_tracks(facts, _edition), do: facts

  @doc "Removes a Release's album link."
  def unlink(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.delete_all(
        from l in ExternalLink,
          where:
            l.subject_type == "release" and l.subject_id == ^release_id and l.source == @source
      )

      MusicBrainz.broadcast()
      :ok
    end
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
