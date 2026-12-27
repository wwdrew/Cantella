defmodule Cantella.Catalogue.Discs do
  @moduledoc """
  The discs of a Release: each one's name and catalogue number, for sets such
  as a double album whose discs carry their own numbers (PHCD-29 and
  PHCD-29X).

  Which of your files is which disc is already known from the Tracks. The
  rest is read in this order, and the first that has an answer wins:

    1. what an Editor confirmed (`ReleaseDisc`, kept in the database)
    2. what the files' own tags say, when the discs differ
    3. what MusicBrainz says: a disc's title, and its catalogue numbers.
       MusicBrainz lists the numbers without saying which disc each belongs
       to, so Cantella only suggests an assignment, from their order and the
       shape of the numbers when those agree. A suggestion is flagged for an
       Editor to check, and is never written to a file unconfirmed.

  Writing a disc's number and name into its files is a Tag Change like any
  other, previewed first, and can be undone from Tag History.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, ExternalLink, Repo, Tagging}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Release, ReleaseDisc, Track}

  @type source :: :confirmed | :tags | :shared | :suggested | :musicbrainz | nil
  @type disc :: %{
          number: integer(),
          tracks: non_neg_integer(),
          expected: non_neg_integer() | nil,
          title: String.t() | nil,
          title_source: source(),
          catalog_number: String.t() | nil,
          catalog_source: source()
        }

  @doc """
  The discs of a Release, in order: `%{discs: [disc], numbers: [number],
  verify?: boolean}`. `numbers` is every catalogue number MusicBrainz lists
  for the release; `verify?` is true while a disc's number is only a
  suggestion. `discs` is empty for a Release of one disc.
  """
  @spec for_release(Ecto.UUID.t()) :: %{
          discs: [disc()],
          numbers: [String.t()],
          verify?: boolean()
        }
  def for_release(release_id) do
    facts = facts(release_id)
    held = held(release_id)

    confirmed =
      Map.new(
        Repo.all(from d in ReleaseDisc, where: d.release_id == ^release_id),
        &{&1.number, &1}
      )

    numbers = numbers(facts)
    mb_discs = Map.new(List.wrap(facts["discs"]), &{&1["position"], &1})
    suggested = suggest(numbers, Map.keys(held) |> Enum.sort())
    tag_numbers = Map.new(held, fn {n, %{catnos: c}} -> {n, c} end)
    per_disc_tags? = per_disc?(tag_numbers)

    discs =
      for {number, info} <- Enum.sort(held) do
        mine = confirmed[number]
        mb = mb_discs[number] || %{}

        {catalog_number, catalog_source} =
          cond do
            mine && mine.catalog_number -> {mine.catalog_number, :confirmed}
            per_disc_tags? && info.catnos != [] -> {hd(info.catnos), :tags}
            info.catnos != [] -> {hd(info.catnos), :shared}
            suggested[number] -> {suggested[number], :suggested}
            true -> {nil, nil}
          end

        {title, title_source} =
          cond do
            mine && mine.title -> {mine.title, :confirmed}
            info.subtitles != [] -> {hd(info.subtitles), :tags}
            mb["title"] -> {mb["title"], :musicbrainz}
            true -> {nil, nil}
          end

        %{
          number: number,
          tracks: info.tracks,
          expected: mb["tracks"],
          title: title,
          title_source: title_source,
          catalog_number: catalog_number,
          catalog_source: catalog_source
        }
      end

    discs = if length(discs) > 1, do: discs, else: []

    %{
      discs: discs,
      numbers: numbers,
      verify?: Enum.any?(discs, &(&1.catalog_source == :suggested))
    }
  end

  # disc number => %{tracks, catnos, subtitles}, from the Tracks and the
  # present files' tags (with edits not yet written).
  defp held(release_id) do
    rows =
      Repo.all(
        from t in Track,
          left_join: f in assoc(t, :audio_files),
          on: is_nil(f.missing_since) and is_nil(f.recycled_at),
          where: t.release_id == ^release_id,
          select: {t.id, t.disc_number, f}
      )

    rows
    |> Enum.group_by(&elem(&1, 1))
    |> Map.new(fn {disc, entries} ->
      files = for {_id, _disc, f} <- entries, f, do: f
      values = Enum.map(files, &Tagging.file_values/1)

      {disc || 1,
       %{
         tracks: entries |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> length(),
         catnos: values |> Enum.map(&one(&1.catalog_number)) |> distinct(),
         subtitles: values |> Enum.map(&one(&1.discsubtitle)) |> distinct()
       }}
    end)
  end

  defp one(nil), do: nil
  defp one(list) when is_list(list), do: list |> Enum.find(&(&1 not in [nil, ""]))
  defp one(value), do: if(value == "", do: nil, else: value)

  defp distinct(values),
    do: values |> Enum.reject(&is_nil/1) |> Enum.uniq_by(&plain/1)

  # The discs carry different numbers: every disc names one, and they differ.
  defp per_disc?(tag_numbers) do
    singles = for {_n, [one]} <- tag_numbers, do: plain(one)

    map_size(tag_numbers) > 1 and length(singles) == map_size(tag_numbers) and
      length(Enum.uniq(singles)) > 1
  end

  defp facts(release_id) do
    Repo.one(
      from l in ExternalLink,
        where: l.subject_type == "release" and l.subject_id == ^release_id,
        where: l.source == "musicbrainz" and l.status == :linked,
        select: fragment("?->'facts'", l.details)
    ) || %{}
  end

  defp numbers(facts) do
    (facts["catalog_numbers"] || List.wrap(facts["catalog_number"]))
    |> List.wrap()
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.uniq_by(&plain/1)
  end

  @doc """
  Which catalogue number goes with which disc, as far as it can be told:
  `%{disc_number => number}`, or `%{}` to ask. Only when there is exactly one
  number per disc, and MusicBrainz's order agrees with the numbers' shape (a
  plain number before the same with a letter added, as PHCD-29 and PHCD-29X).
  """
  @spec suggest([String.t()], [integer()]) :: %{integer() => String.t()}
  def suggest(numbers, disc_numbers) do
    discs = Enum.sort(disc_numbers)

    if length(discs) > 1 and length(numbers) == length(discs) and
         numbers == Enum.sort_by(numbers, &{String.length(plain(&1)), plain(&1)}),
       do: discs |> Enum.zip(numbers) |> Map.new(),
       else: %{}
  end

  defp plain(nil), do: nil

  defp plain(value),
    do: value |> to_string() |> String.downcase() |> String.replace(~r/[\s._\/-]/u, "")

  ## Confirming

  @doc """
  Records what an Editor says about the discs: `[%{number, catalog_number,
  title}]`. Blank values clear that detail. Kept in the database only.
  """
  @spec confirm(Scope.t(), Ecto.UUID.t(), [map()]) :: :ok | {:error, term()}
  def confirm(%Scope{} = scope, release_id, discs) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Release{} <- Repo.get(Release, release_id) || {:error, :not_found} do
      now = DateTime.utc_now(:second)

      rows =
        for d <- discs,
            number = d[:number] || d["number"],
            is_integer(number),
            do: %{
              id: Ecto.UUID.generate(),
              release_id: release_id,
              number: number,
              catalog_number: blank(d[:catalog_number] || d["catalog_number"]),
              title: blank(d[:title] || d["title"]),
              user_id: scope.user.id,
              inserted_at: now,
              updated_at: now
            }

      Repo.insert_all(ReleaseDisc, rows,
        on_conflict: {:replace, [:catalog_number, :title, :user_id, :updated_at]},
        conflict_target: [:release_id, :number]
      )

      Cantella.Severity.Releases.invalidate()
      :ok
    end
  end

  @doc "Confirms what is shown now: each disc's number and name as they stand."
  @spec confirm_shown(Scope.t(), Ecto.UUID.t()) :: :ok | {:error, term()}
  def confirm_shown(%Scope{} = scope, release_id) do
    %{discs: discs} = for_release(release_id)

    confirm(
      scope,
      release_id,
      for(d <- discs, do: %{number: d.number, catalog_number: d.catalog_number, title: d.title})
    )
  end

  @doc "Takes back what was confirmed, so the discs are read from the files again."
  @spec forget(Scope.t(), Ecto.UUID.t()) :: :ok | {:error, term()}
  def forget(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.delete_all(from d in ReleaseDisc, where: d.release_id == ^release_id)
      Cantella.Severity.Releases.invalidate()
      :ok
    end
  end

  defp blank(nil), do: nil

  defp blank(text) when is_binary(text) do
    case String.trim(text) do
      "" -> nil
      text -> text
    end
  end

  @doc """
  The ids of the Releases whose discs' numbers are only a suggestion: more
  than one disc, MusicBrainz lists as many numbers, and nobody has confirmed
  them.
  """
  @spec unverified_release_ids() :: [Ecto.UUID.t()]
  def unverified_release_ids do
    candidates =
      Repo.all(
        from l in ExternalLink,
          where:
            l.subject_type == "release" and l.source == "musicbrainz" and l.status == :linked,
          where:
            fragment(
              "jsonb_array_length(coalesce(?->'facts'->'catalog_numbers', '[]'::jsonb)) > 1",
              l.details
            ),
          select: l.subject_id
      )

    for id <- candidates, for_release(id).verify?, do: id
  end

  ## Writing the tags

  @doc """
  What writing each disc's confirmed number and name into its files would do
  (a Tag Planner plan), for a preview. Only confirmed values are written, and
  only the files that differ are touched.
  """
  @spec tag_plan(Scope.t(), Ecto.UUID.t()) :: {:ok, Release.t(), map()} | {:error, term()}
  def tag_plan(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, release} <- Catalogue.get_release(scope, release_id) do
      confirmed =
        Map.new(
          Repo.all(from d in ReleaseDisc, where: d.release_id == ^release_id),
          &{&1.number, &1}
        )

      tracks =
        for track <- release.tracks,
            disc = confirmed[track.disc_number || 1],
            edits = disc_edits(disc),
            edits != %{},
            into: %{},
            do: {track.id, edits}

      with {:ok, plan} <- Tagging.plan(scope, release, %{release: %{}, tracks: tracks}) do
        {:ok, release, plan}
      end
    end
  end

  defp disc_edits(disc) do
    %{catalog_number: disc.catalog_number, discsubtitle: disc.title}
    |> Map.reject(fn {_field, value} -> is_nil(value) end)
  end

  @doc """
  The preview in plain terms: `%{groups: [%{catalog_number, title, files}],
  unwritable: count}`, one group per number and name that would be written.
  """
  @spec tag_preview(Scope.t(), Ecto.UUID.t()) :: {:ok, map()} | {:error, term()}
  def tag_preview(%Scope{} = scope, release_id) do
    with {:ok, _release, plan} <- tag_plan(scope, release_id) do
      groups =
        plan.files
        |> Enum.group_by(fn entry ->
          {new(entry, :catalog_number), new(entry, :discsubtitle)}
        end)
        |> Enum.map(fn {{catno, title}, entries} ->
          %{catalog_number: catno, title: title, files: length(entries)}
        end)
        |> Enum.sort_by(&{&1.catalog_number || "", &1.title || ""})

      {:ok, %{groups: groups, unwritable: length(plan.unwritable)}}
    end
  end

  defp new(entry, field) do
    case entry.fields[field] do
      {_old, new} -> new
      nil -> nil
    end
  end

  @doc "Records the Tag Change `tag_plan/2` previewed and queues writing it."
  @spec write_tags(Scope.t(), Ecto.UUID.t()) :: term()
  def write_tags(%Scope{} = scope, release_id) do
    with {:ok, release, plan} <- tag_plan(scope, release_id),
         true <- plan.files != [] || {:error, :nothing_to_write} do
      Tagging.create_change(scope, release, plan)
    end
  end
end
