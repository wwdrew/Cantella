defmodule Cantella.MusicBrainz.DiscIds do
  @moduledoc """
  Which MusicBrainz releases a ripped disc is, from its rip log's table of
  contents (#207). The disc ID names one pressing's exact track layout, so
  it pins the edition where AcoustID can only name the album: every
  pressing sounds the same, but they're rarely laid out the same.

  The table of contents goes with the ID, so when nobody has added this
  disc ID to MusicBrainz yet, MusicBrainz looks for releases whose discs
  have nearly the same layout instead. Those answers are `exact: false`:
  good evidence, but not proof. Only the table of contents is sent, never
  audio or file names.
  """

  import Ecto.Query

  alias Cantella.{ExternalLink, MusicBrainz, Repo}
  alias Cantella.RipLogs.{Databases, Log}

  @doc """
  What a Release's rip logs say it is, every disc asked once:

    * `{:ok, {:exact, releases}}`: the releases every disc MusicBrainz
      knows by ID is on (so a multi-disc set must agree)
    * `{:ok, {:near, releases}}`: no disc known by ID, but releases with
      nearly the same layout
    * `{:ok, :none}`: no log, or nothing found
    * `{:error, :unavailable}`
  """
  def for_release(release_id) do
    with {:ok, found, _coverage} <- survey(release_id), do: {:ok, found}
  end

  @doc """
  `for_release/1` with how much of the set it could check: `{:ok, found,
  %{"discs" => files' discs, "logs" => discs with a rip log, "known" =>
  discs MusicBrainz knows by ID}`. A disc without a log, or one MusicBrainz
  doesn't know, is left out of the answer, so the answer may cover only part
  of the set.
  """
  def survey(release_id) do
    tocs =
      from(l in Log,
        where: l.release_id == ^release_id and fragment("cardinality(?) > 0", l.toc),
        order_by: [l.disc_number, l.session],
        select: {l.toc, l.audio_tracks}
      )
      |> Repo.all()
      |> Enum.uniq_by(fn {toc, count} -> Databases.musicbrainz_disc_id(toc, count) end)

    tocs
    |> Enum.reduce_while({:ok, []}, fn {toc, count}, {:ok, acc} ->
      case lookup(toc, count) do
        {:ok, found} -> {:cont, {:ok, [found | acc]}}
        {:error, :not_found} -> {:cont, {:ok, acc}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, found} ->
        found = Enum.reverse(found)

        coverage = %{
          "discs" => local_discs(release_id),
          "logs" => length(tocs),
          "known" => Enum.count(found, & &1.exact)
        }

        {:ok, decide(found), coverage}

      error ->
        error
    end
  end

  @doc """
  Releases already linked to a MusicBrainz release, by anything but their
  disc ID, whose rip logs haven't been checked against it yet:
  `[{release_id, title}]`.
  """
  def unchecked do
    Repo.all(
      from l in ExternalLink,
        join: r in Cantella.Catalogue.Release,
        as: :release,
        on: r.id == l.subject_id,
        where: l.subject_type == "release" and l.source == "musicbrainz" and l.status == :linked,
        where: l.origin != :disc_id,
        where: not fragment("? \\? 'disc_checked'", l.details),
        where: exists(from g in Log, where: g.release_id == parent_as(:release).id),
        distinct: true,
        select: {r.id, r.title}
    )
  end

  @doc """
  Checks a linked Release against its rip logs. When the disc is one
  release MusicBrainz knows, and that isn't the linked one, it's offered
  as a conflict to settle, unless it was turned down before. Never
  relinks by itself.
  """
  def check(release_id) do
    with %ExternalLink{} = link <- MusicBrainz.linked("release", release_id),
         {:ok, found, coverage} <- survey(release_id) do
      case found do
        {:exact, [%{"id" => id} = other]} when id != link.external_id ->
          unless Repo.get_by(
                   ExternalLink,
                   MusicBrainz.subject("release", release_id) ++ [external_id: id]
                 ) ||
                   covers_fewer_discs?(other, link, local_discs(release_id)) do
            conflict =
              MusicBrainz.insert_link!(
                "release",
                release_id,
                id,
                other["title"],
                :conflict,
                :disc_id
              )

            conflict
            |> Ecto.Changeset.change(details: Map.put(conflict.details, "disc_check", coverage))
            |> Repo.update!()

            MusicBrainz.broadcast()
          end

        _agrees_or_unsure ->
          :ok
      end

      link
      |> Ecto.Changeset.change(details: Map.put(link.details, "disc_checked", true))
      |> Repo.update!()

      :ok
    else
      nil -> :ok
      error -> error
    end
  end

  @doc """
  Whether the disc ID's release is only part of what's linked: it has fewer
  discs than the files do, and the linked release has as many as the files.
  A rip log covers one disc, and a disc in a two-disc edition is often the
  same pressing as the single-disc one, so its ID can't tell them apart
  and isn't a reason to swap the link.
  """
  def covers_fewer_discs?(other, link, local_discs) do
    theirs = length(other["media"] || [])

    linked =
      link.details
      |> get_in(["facts", "tracks"])
      |> List.wrap()
      |> Enum.map(& &1["disc"])
      |> Enum.uniq()
      |> length()

    theirs > 0 and theirs < local_discs and linked >= local_discs
  end

  defp local_discs(release_id) do
    Repo.one(
      from t in Cantella.Catalogue.Track,
        where: t.release_id == ^release_id,
        select: count(t.disc_number, :distinct)
    ) || 0
  end

  defp decide(found) do
    {exact, near} = Enum.split_with(found, & &1.exact)

    cond do
      exact != [] ->
        shared =
          exact
          |> Enum.map(fn disc -> MapSet.new(disc.releases, & &1["id"]) end)
          |> Enum.reduce(&MapSet.intersection/2)

        case Enum.filter(hd(exact).releases, &(&1["id"] in shared)) do
          [] -> :none
          releases -> {:exact, releases}
        end

      near != [] ->
        {:near, near |> Enum.flat_map(& &1.releases) |> Enum.uniq_by(& &1["id"])}

      true ->
        :none
    end
  end

  @doc """
  The releases holding the disc: `{:ok, %{disc_id, exact, releases}}`,
  each release MusicBrainz's own map plus `"matched_media"`, the
  positions of its media the disc ID is attached to (empty when not
  exact). `{:error, :not_found}` when MusicBrainz knows no such disc,
  `{:error, :unavailable}` when it didn't answer.
  """
  def lookup(toc, audio_tracks) do
    disc_id = Databases.musicbrainz_disc_id(toc, audio_tracks)
    toc_param = toc |> Databases.musicbrainz_toc(audio_tracks) |> Enum.join(" ")

    case MusicBrainz.get("/discid/#{disc_id}",
           toc: toc_param,
           cdstubs: "no",
           inc: "labels+release-groups+artist-credits"
         ) do
      {:ok, %{"releases" => [_ | _] = releases} = found} ->
        exact = Map.has_key?(found, "id")

        {:ok,
         %{
           disc_id: disc_id,
           exact: exact,
           releases: Enum.map(releases, &Map.put(&1, "matched_media", matched(&1, disc_id)))
         }}

      {:ok, _none} ->
        {:error, :not_found}

      error ->
        error
    end
  end

  defp matched(release, disc_id) do
    for medium <- release["media"] || [],
        Enum.any?(medium["discs"] || [], &(&1["id"] == disc_id)),
        do: medium["position"]
  end
end
