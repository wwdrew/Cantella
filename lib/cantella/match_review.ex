defmodule Cantella.MatchReview do
  @moduledoc """
  Matches worth a second look: every Release linked to a MusicBrainz release
  whose details disagree with its own, however the link was made (the files'
  own tags, a rip log, Cantella's search, or an Editor).

  Each row says why it was flagged, in the album's own terms, and can look
  for a release that fits better. Switching a link changes the database
  only, never a file, and can be put back.
  """
  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, Editions, ExternalLink, MusicBrainz, Repo, Tagging}
  alias Cantella.Accounts.Scope
  alias Cantella.ArtistProfiles.Profile
  alias Cantella.Catalogue.{Credits, Release}
  alias Cantella.BoxSets.BoxSet
  alias Cantella.Editions.Candidate
  alias Cantella.LinkConflicts.Compare

  @various_artists "variousartists"
  # A linked release this many times bigger (or smaller) than the files.
  @size_ratio 1.5

  # A warning is a detail that differs on what is probably the right
  # release; an error is a link that is probably wrong.
  @warnings [:tags, :number_confirmed]

  # An album of a box set linked to the box's own MusicBrainz release: several
  # albums on one release, a long tracklist and the box's number are what it
  # looks like, not a mistake.
  @box_normal [:shared, :size, :catalog_number, :tags, :number_confirmed]

  @type reason :: %{kind: atom(), level: :error | :warning, text: String.t()}
  @type row :: %{
          level: :error | :warning,
          fix: :match | :tags,
          release: Release.t(),
          link: ExternalLink.t(),
          reasons: [reason()],
          score: non_neg_integer() | nil,
          origin: String.t(),
          state: :idle | :looking | :looked,
          better: [Candidate.t()]
        }

  @doc "The albums to look at again, by artist and title; none unless the user can edit."
  @spec list(Scope.t()) :: [row()]
  def list(%Scope{} = scope) do
    if Authorization.can?(scope, :edit_library) do
      links = linked()
      shared = shared(links)
      aliases = aliases(links)
      discogs = discogs_numbers(links)

      rows =
        for {link, release} <- links,
            row = row(link, release, shared, aliases, discogs),
            do: row

      # Wrong matches before warnings; by artist within each.
      Enum.sort_by(rows, &(&1.level == :warning))
    else
      []
    end
  end

  @doc "What the kinds of reason are called, for a summary."
  @spec kind_name(atom()) :: String.t()
  def kind_name(:ripped), do: "A ripped disc linked to a download, record or tape"
  def kind_name(:catalog_number), do: "A different catalogue number"

  def kind_name(:number_confirmed),
    do: "A catalogue number that Discogs or a prefix suggests MusicBrainz has wrong"

  def kind_name(:tags),
    do:
      "Most likely the right release, but your catalogue number differs (fix the tag, or it is another pressing)"

  def kind_name(:barcode), do: "A different barcode"
  def kind_name(:shared), do: "One MusicBrainz release linked to several of your albums"
  def kind_name(:size), do: "A very different number of tracks"
  def kind_name(:artist), do: "A different artist"

  defp linked do
    Repo.all(
      from l in ExternalLink,
        join: r in Release,
        on: r.id == l.subject_id,
        where: l.subject_type == "release" and l.source == "musicbrainz" and l.status == :linked,
        where: is_nil(r.uncatalogued_kind),
        select: {l, r}
    )
    |> Enum.map(fn {l, r} -> {l, Repo.preload(r, [:artist, :box_set])} end)
    |> Enum.sort_by(fn {_l, r} ->
      {String.downcase((r.artist && r.artist.name) || ""), r.title}
    end)
  end

  # MusicBrainz release id => the albums linked to it, when several are.
  defp shared(links) do
    ids = for {l, _r} <- links, do: l.external_id

    Repo.all(
      from l in ExternalLink,
        join: r in Release,
        on: r.id == l.subject_id,
        where: l.subject_type == "release" and l.source == "musicbrainz" and l.status == :linked,
        where: l.external_id in ^ids,
        select: {l.external_id, r.id, r.title}
    )
    |> Enum.group_by(&elem(&1, 0), fn {_, id, title} -> {id, title} end)
    |> Enum.filter(fn {_id, releases} -> length(releases) > 1 end)
    |> Map.new()
  end

  # Artist id => the other names MusicBrainz gives it.
  defp aliases(links) do
    ids = for {_l, r} <- links, r.artist_id, uniq: true, do: r.artist_id

    Repo.all(from p in Profile, where: p.artist_id in ^ids, select: {p.artist_id, p.facts})
    |> Map.new(fn {id, facts} ->
      {id, List.wrap(facts["aliases"]) ++ List.wrap(facts["now"])}
    end)
  end

  # Release id => the catalogue numbers its linked Discogs release gives.
  defp discogs_numbers(links) do
    ids = for {_l, r} <- links, do: r.id

    Repo.all(
      from l in ExternalLink,
        where: l.subject_type == "release" and l.source == "discogs" and l.status == :linked,
        where: l.subject_id in ^ids,
        select: {l.subject_id, l.details}
    )
    |> Map.new(fn {id, details} ->
      numbers =
        (get_in(details, ["facts", "catalog_number"]) || "")
        |> List.wrap()
        |> Enum.flat_map(&String.split(to_string(&1), ","))

      {id, numbers}
    end)
  end

  defp row(link, release, shared, aliases, discogs) do
    ours = Editions.ours(release)
    side = if link.details["facts"], do: Compare.check(ours, link)
    facts = link.details["facts"] || %{}

    reasons =
      [
        side && ripped(side, ours, facts),
        side && catalog_number(side, link, ours, facts, discogs[release.id]),
        side && barcode(side, ours, facts),
        shared(link, release, shared),
        side && size(ours, facts),
        side && artist(release, facts, aliases)
      ]
      |> Enum.filter(&is_map/1)
      |> Enum.reject(&(boxed?(release, link, facts) and &1.kind in @box_normal))
      |> Enum.map(&Map.put(&1, :level, if(&1.kind in @warnings, do: :warning, else: :error)))
      |> Enum.reject(&acknowledged?(link, &1))

    if reasons != [] do
      {state, better} = look(link, release, side && side.score)
      level = if Enum.any?(reasons, &(&1.level == :error)), do: :error, else: :warning

      %{
        release: release,
        link: link,
        level: level,
        fix: if(level == :warning, do: :tags, else: :match),
        reasons: reasons,
        score: side && side.score,
        origin: origin(link.origin),
        state: state,
        better: better
      }
    end
  end

  ## Why a row was flagged

  defp ripped(side, ours, facts) do
    if "ripped" in side.disagrees do
      %{
        kind: :ripped,
        text:
          "You have a rip log for “#{ours.title}”, so it was ripped from a disc, but the linked " <>
            "release is #{join(facts["media"], "a different format")}."
      }
    end
  end

  defp catalog_number(side, link, ours, facts, discogs) do
    if "catalog_number" in side.disagrees do
      theirs = join(numbers(facts), "another")

      numbers =
        "Your catalogue number is #{ours.catalog_number}, but the linked release's is #{theirs}."

      cond do
        # Another source backs the tags: MusicBrainz may be the one that's off.
        confirmed(ours, facts, discogs) == :discogs ->
          %{
            kind: :number_confirmed,
            text:
              "Discogs gives #{ours.catalog_number} too, like your tags, but MusicBrainz " <>
                "gives #{theirs}. MusicBrainz may be the one that's off."
          }

        confirmed(ours, facts, discogs) == :prefix ->
          %{
            kind: :number_confirmed,
            text:
              "MusicBrainz gives #{theirs}, which is your #{ours.catalog_number} without its " <>
                "prefix. It may just be incomplete."
          }

        # One barcode is one pressing: the right release, so the tag differs.
        "barcode" in side.agrees ->
          %{kind: :tags, text: "The barcode matches, so this is the right release. " <> numbers}

        # Chosen by your files' own MusicBrainz tag or by you, and the number is
        # the only thing that differs: most likely the right album, so either
        # the tag is off or this is another pressing of it. Never "wrong".
        trusted_link?(link) and only_number_differs?(side) ->
          %{
            kind: :tags,
            text:
              "Nothing else disagrees, and the link comes from #{chose(link)}, so this is " <>
                "most likely the right album. " <>
                numbers <> " Either the tag is off, or this is another pressing of it."
          }

        true ->
          %{kind: :catalog_number, text: numbers}
      end
    end
  end

  # Whether this album belongs to a box set and its link is that box's release:
  # the box is matched to this same MusicBrainz release, or its catalogue
  # number is one of the linked release's.
  defp boxed?(%Release{box_set: %BoxSet{} = box}, link, facts) do
    (box.source == "musicbrainz" and box.external_id == link.external_id) or
      box_number?(box.catalog_number, facts)
  end

  defp boxed?(_release, _link, _facts), do: false

  defp box_number?(number, facts) when is_binary(number) do
    mine = Editions.comparable(:catalog_number, number)

    mine not in [nil, ""] and
      facts
      |> numbers()
      |> Enum.flat_map(&String.split(to_string(&1), ","))
      |> Enum.any?(&(Editions.comparable(:catalog_number, &1) == mine))
  end

  defp box_number?(_number, _facts), do: false

  # Every catalogue number the linked release has (links saved before that
  # kept only the first).
  defp numbers(facts), do: List.wrap(facts["catalog_numbers"] || facts["catalog_number"])

  defp trusted_link?(link), do: link.origin in [:tags, :confirmed, :added]

  defp only_number_differs?(side), do: side.disagrees -- ["lengths"] == ["catalog_number"]

  defp chose(%{origin: :tags}), do: "your files' own MusicBrainz tag"
  defp chose(_link), do: "your own choice"

  # What backs the tags' number up: Discogs giving the same one, or
  # MusicBrainz's being only theirs without a prefix ("3443-0" for "NB 3443-0").
  defp confirmed(ours, facts, discogs) do
    mine = Editions.comparable(:catalog_number, ours.catalog_number)

    cond do
      Enum.any?(List.wrap(discogs), &(Editions.comparable(:catalog_number, &1) == mine)) ->
        :discogs

      Enum.any?(Enum.flat_map(numbers(facts), &String.split(to_string(&1), ",")), fn theirs ->
        theirs = Editions.comparable(:catalog_number, theirs)
        is_binary(theirs) and byte_size(theirs) >= 4 and String.ends_with?(mine || "", theirs)
      end) ->
        :prefix

      true ->
        nil
    end
  end

  # What an Editor has acknowledged on this link: all of it (older marks), or
  # only the kinds listed, so something new on the album still shows.
  defp acknowledged?(link, reason) do
    case link.details["review_ok"] do
      true -> true
      kinds when is_list(kinds) -> Atom.to_string(reason.kind) in kinds
      _ -> false
    end
  end

  defp barcode(side, ours, facts) do
    if "barcode" in side.disagrees do
      %{
        kind: :barcode,
        text:
          "Your barcode is #{ours.barcode}, but the linked release's is " <>
            "#{join(facts["barcode"], "another")}."
      }
    end
  end

  defp shared(link, release, shared) do
    with [_, _ | _] = all <- shared[link.external_id] do
      others = for {id, title} <- all, id != release.id, do: "“#{title}”"

      %{
        kind: :shared,
        text:
          "#{Enum.join(others, ", ")} " <>
            if(length(others) == 1, do: "is", else: "are") <>
            " linked to this same MusicBrainz release, and it can only be one of them."
      }
    end
  end

  defp size(ours, facts) do
    theirs = length(List.wrap(facts["tracks"]))

    if ours.tracks > 0 and theirs > 0 and
         max(ours.tracks, theirs) / min(ours.tracks, theirs) >= @size_ratio do
      %{
        kind: :size,
        text:
          "The linked release lists #{theirs} #{plural(theirs, "track")}; your files have #{ours.tracks}."
      }
    end
  end

  # An album artist that is really another artist: by name, then by the
  # other names MusicBrainz gives your artist.
  defp artist(%Release{artist: nil}, _facts, _aliases), do: nil

  defp artist(release, facts, aliases) do
    theirs = facts["album_artist"]
    names = [release.artist.name | Map.get(aliases, release.artist.id, [])]

    if is_binary(theirs) and theirs != "" and Credits.loose(theirs) != @various_artists and
         Credits.loose(release.artist.name) != @various_artists and
         Enum.all?(names, &(Credits.loose(&1) != Credits.loose(theirs))) do
      %{
        kind: :artist,
        text:
          "The linked release is by #{theirs}; this album is filed under #{release.artist.name}."
      }
    end
  end

  defp origin(:tags), do: "Your files' own MusicBrainz tag chose this link."
  defp origin(:matched), do: "Cantella chose this link from the album's details."
  defp origin(:disc_id), do: "Cantella chose this link from the rip log's disc ID."
  defp origin(:confirmed), do: "You chose this link."
  defp origin(:added), do: "You pasted this link."
  defp origin(_), do: "This link was made by Cantella."

  defp join(value, fallback) do
    case value |> List.wrap() |> Enum.reject(&(&1 in [nil, ""])) do
      [] -> fallback
      list -> Enum.map_join(list, ", ", &to_string/1)
    end
  end

  defp plural(1, word), do: word
  defp plural(_, word), do: word <> "s"

  ## Better matches

  # Where a row's search for something better stands, and what it found that
  # fits better than the link in place.
  defp look(link, release, score) do
    cond do
      link.details["reviewing"] ->
        {:looking, []}

      link.details["reviewed_at"] ->
        search = Editions.search_for(release.id, "musicbrainz")

        better =
          for c <- (search && search.candidates) || [],
              is_nil(c.rejection),
              s = Editions.score(c),
              s > (score || 0),
              do: c

        {:looked, Enum.sort_by(better, &(-Editions.score(&1)))}

      true ->
        {:idle, []}
    end
  end

  @doc "Starts looking for better matches for one album (or `:all` that haven't been looked at)."
  @spec look_for_better(Scope.t(), Ecto.UUID.t() | :all) ::
          {:ok, non_neg_integer()} | {:error, term()}
  def look_for_better(%Scope{} = scope, :all) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      ids =
        for row <- list(scope), row.fix == :match, row.state == :idle, do: row.release.id

      Enum.each(ids, &queue_look(&1))
      {:ok, length(ids)}
    end
  end

  def look_for_better(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %ExternalLink{} <- MusicBrainz.linked("release", release_id) do
      queue_look(release_id)
      {:ok, 1}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp queue_look(release_id) do
    with %ExternalLink{} = link <- MusicBrainz.linked("release", release_id),
         %Release{title: title} <- Repo.get(Release, release_id) do
      link
      |> Ecto.Changeset.change(
        details: link.details |> Map.put("reviewing", true) |> Map.delete("reviewed_at")
      )
      |> Repo.update!()

      MusicBrainz.queue(
        %{"task" => "review_edition", "release_id" => release_id},
        "MusicBrainz · look for a better match for #{title}",
        3
      )
    end
  end

  ## Changing a link, and putting it back

  @doc """
  Links an album to one of the better matches found for it, in place of its
  current link, which is remembered as turned down and can be put back.
  """
  @spec switch(Scope.t(), Ecto.UUID.t()) :: {:ok, ExternalLink.t()} | {:error, term()}
  def switch(%Scope{} = scope, candidate_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Candidate{} = candidate <- Repo.get(Candidate, candidate_id) |> Repo.preload(:search),
         release_id = candidate.search.release_id,
         %ExternalLink{} = old <- MusicBrainz.linked("release", release_id) do
      replace(scope, release_id, old, candidate.external_id, candidate.title, fn ->
        Repo.delete_all(from c in Candidate, where: c.search_id == ^candidate.search_id)
      end)
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  Links an album to the MusicBrainz release an Editor pasted the link of, in
  place of its current link, which is remembered as turned down and can be
  put back. For when the right release isn't among those found.
  """
  @spec switch_to_link(Scope.t(), Ecto.UUID.t(), String.t() | nil) ::
          {:ok, ExternalLink.t()} | {:error, term()}
  def switch_to_link(%Scope{} = scope, release_id, text) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         [_, id] <-
           Regex.run(~r"musicbrainz\.org/release/([0-9a-f-]{36})", text || "") ||
             {:error, "That isn't a MusicBrainz release link."},
         %ExternalLink{} = old <-
           MusicBrainz.linked("release", release_id) || {:error, :not_found},
         :ok <-
           if(old.external_id == id,
             do: {:error, "That is the release it's linked to already."},
             else: :ok
           ) do
      replace(scope, release_id, old, id, nil, fn -> :ok end)
    end
  end

  defp replace(scope, release_id, old, id, name, after_switch) do
    Repo.transaction(fn ->
      old |> Ecto.Changeset.change(status: :rejected, user_id: scope.user.id) |> Repo.update!()

      case MusicBrainz.link_release_by_user(scope, release_id, id, name, :confirmed) do
        {:ok, new} ->
          old
          |> Ecto.Changeset.change(
            details: old.details |> Map.put("replaced_by", new.id) |> Map.delete("reviewed_at")
          )
          |> Repo.update!()

          after_switch.()
          new

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
  end

  @doc "The links switched by hand that can be put back, newest first: `%{release, old, new}`."
  @spec switched(Scope.t()) :: [map()]
  def switched(%Scope{} = scope) do
    if Authorization.can?(scope, :edit_library) do
      Repo.all(
        from o in ExternalLink,
          join: n in ExternalLink,
          on: n.id == type(fragment("(? ->> 'replaced_by')", o.details), :binary_id),
          join: r in Release,
          on: r.id == o.subject_id,
          where: o.status == :rejected and n.status == :linked,
          order_by: [desc: o.updated_at],
          select: %{release: r, old: o, new: n}
      )
    else
      []
    end
  end

  @doc "Puts a switched album back on its old link; the one switched to is turned down."
  @spec put_back(Scope.t(), Ecto.UUID.t()) :: :ok | {:error, term()}
  def put_back(%Scope{} = scope, old_link_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %ExternalLink{status: :rejected} = old <- Repo.get(ExternalLink, old_link_id),
         new_id when is_binary(new_id) <- old.details["replaced_by"],
         %ExternalLink{status: :linked} = new <- Repo.get(ExternalLink, new_id) do
      {:ok, _} =
        Repo.transaction(fn ->
          new
          |> Ecto.Changeset.change(status: :rejected, user_id: scope.user.id)
          |> Repo.update!()

          old
          |> Ecto.Changeset.change(
            status: :linked,
            user_id: scope.user.id,
            details: Map.delete(old.details, "replaced_by")
          )
          |> Repo.update!()
        end)

      MusicBrainz.broadcast()
      :ok
    else
      nil -> {:error, :not_found}
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  # What writing the linked release's ID into an album's files would change:
  # the MusicBrainz album ID, the one tag a switch leaves pointing at the old
  # release.
  defp id_plan(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %ExternalLink{external_id: id} <- MusicBrainz.linked("release", release_id),
         {:ok, release} <- Catalogue.get_release(scope, release_id),
         {:ok, plan} <-
           Tagging.plan(scope, release, %{release: %{release_mbid: id}, tracks: %{}}) do
      {:ok, release, id, plan}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  What putting an album's current link into its files would change:
  `%{id, files, unwritable}`. Nothing is written.
  """
  @spec id_preview(Scope.t(), Ecto.UUID.t()) :: {:ok, map()} | {:error, term()}
  def id_preview(%Scope{} = scope, release_id) do
    with {:ok, _release, id, plan} <- id_plan(scope, release_id) do
      {:ok, %{id: id, files: length(plan.files), unwritable: length(plan.unwritable)}}
    end
  end

  @doc "Records the Tag Change `id_preview/2` showed and queues writing it; undone from Tag History."
  @spec write_id(Scope.t(), Ecto.UUID.t()) :: term()
  def write_id(%Scope{} = scope, release_id) do
    with {:ok, release, _id, plan} <- id_plan(scope, release_id),
         true <- plan.files != [] || {:error, :nothing_to_write} do
      Tagging.create_change(scope, release, plan)
    end
  end

  @doc """
  Acknowledges what is flagged on an album's link (`kinds`, as shown): those
  leave the list, and anything else, or anything new, still shows.
  """
  @spec mark_fine(Scope.t(), Ecto.UUID.t(), [atom()]) :: :ok | {:error, term()}
  def mark_fine(%Scope{} = scope, link_id, kinds) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %ExternalLink{status: :linked, source: "musicbrainz"} = link <-
           Repo.get(ExternalLink, link_id) do
      link
      |> Ecto.Changeset.change(
        details:
          Map.put(
            link.details,
            "review_ok",
            Enum.uniq(List.wrap(link.details["review_ok"]) ++ Enum.map(kinds, &Atom.to_string/1))
          )
      )
      |> Repo.update!()

      MusicBrainz.broadcast()
      :ok
    else
      _ -> {:error, :not_found}
    end
  end
end
