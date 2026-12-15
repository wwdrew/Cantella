defmodule Cantella.Tagging.BulkFields do
  @moduledoc """
  The fields that belong to a level, read across all of its files, so one
  fix sets a field everywhere at once: an Artist's names, sort names and
  IDs on every Release they're album artist of; an album's title, dates
  and type across its editions; one Release's own fields.

  Each field lists every value its files hold, with how many files and
  Releases hold it, and what MusicBrainz and Discogs say. A field needs a
  fix when its files disagree, some are empty, or the sources say
  otherwise. Fixing sets one value on every file at the level that
  doesn't have it (locked fields keep theirs), recorded as one Tag Change
  written straight away and undone like any other.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo, Tagging}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Artist, Release, ReleaseGroup, Track}
  alias Cantella.Library.AudioFile
  alias Cantella.Tagging.{Fields, Locks, Pending, TagChangeFile}

  # Fields of a Track's credit: read only where this Artist is the credit.
  @track_fields [:artist, :artist_sort, :artist_mbid]

  @fields %{
    artist: [
      :album_artist,
      :album_artist_sort,
      :album_artist_mbid,
      :artist,
      :artist_sort,
      :artist_mbid,
      :genre
    ],
    album: [:album, :album_artist, :original_date, :genre, :release_type, :release_group_mbid],
    release:
      [:album, :album_artist, :album_artist_sort, :date, :original_date, :genre, :compilation] ++
        [:release_type, :release_status, :language, :script, :comment] ++
        Cantella.Catalogue.TagFields.edition_fields() ++ [:album_artist_mbid, :release_mbid]
  }

  @doc "The fields a level reads and fixes, in the order shown."
  def fields(level), do: Map.fetch!(@fields, level)

  @doc """
  Every field at the level: `[%{field, label, values: [%{value, files,
  releases}], sources: [%{value, releases}], needs_fix?, writing}]`,
  those needing a fix or being written first. `writing` is `%{done, total}` while a Tag
  Change setting the field on the level's files is still being written,
  nil otherwise; read from the database, so it holds across reloads. `subject` is `{:artist, id}`, `{:album, release_group_id}`
  or `{:release, id}`. Sources are shown to Editors only.
  """
  def read(%Scope{} = scope, subject) do
    with :ok <- Authorization.authorize(scope, :view_library),
         {:ok, level, releases} <- releases(subject) do
      editor? = Authorization.can?(scope, :edit_library)
      ids = Enum.map(releases, & &1.id)

      # Read while a write may be going on, so the waiting edits come first.
      Pending.preloaded(file_ids(ids), fn ->
        {:ok, rows(level, subject, releases, editor?)}
      end)
    end
  end

  # Rows needing a fix, or being written, come first: a row keeps its
  # place from Write until its files are done.
  defp rows(level, subject, releases, editor?) do
    files = files(level, subject, releases)
    sources = if editor?, do: sources(releases), else: %{}
    writing = writing(files)

    rows =
      for field <- fields(level) do
        values = values(files, field)
        theirs = Map.get(sources, field, [])
        ours = values |> Enum.map(& &1.value) |> Enum.reject(&is_nil/1) |> MapSet.new()

        %{
          field: field,
          label: Fields.label(field),
          values: values,
          sources: theirs,
          writing: writing[to_string(field)],
          needs_fix?:
            length(values) > 1 or
              Enum.any?(theirs, &(not MapSet.member?(ours, &1.value))) or
              (values != [] and Enum.all?(values, &is_nil(&1.value)) and theirs != [])
        }
      end

    Enum.sort_by(rows, &(not (&1.needs_fix? or &1.writing != nil)))
  end

  defp file_ids(release_ids) do
    from f in AudioFile,
      join: t in Track,
      on: f.track_id == t.id,
      where: t.release_id in ^release_ids,
      select: f.id
  end

  @doc """
  What setting `field` to `value` across the level would write, to
  preview before `create/3`: a tag plan (`files`, `unwritable`,
  `notices`) with `field`, `value`, `subject` and `locked` (how many
  files a lock keeps as they are).
  """
  def plan(%Scope{} = scope, subject, field, value) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, level, releases} <- releases(subject),
         true <- field in fields(level) || {:error, :not_a_field},
         {:ok, value} <- parse(field, value) do
      locks = releases |> Enum.map(& &1.id) |> Locks.for_releases()

      {entries, locked} =
        level
        |> files(subject, releases)
        |> for_field(field)
        |> Enum.reduce({[], 0}, fn file, {entries, locked} ->
          current = Tagging.file_values(file)

          cond do
            Tagging.same_value?(current[field], value) -> {entries, locked}
            locked?(locks, file, field) -> {entries, locked + 1}
            true -> {[Tagging.build_entry(file, current, %{field => value}) | entries], locked}
          end
        end)

      if entries == [] do
        {:error, :unchanged}
      else
        plan = Tagging.split_writable(Enum.sort_by(entries, & &1.file.relative_path))

        notices =
          if locked > 0,
            do: plan.notices ++ ["#{locked} locked file(s) keep their #{Fields.label(field)}."],
            else: plan.notices

        {:ok,
         Map.merge(plan, %{
           field: field,
           value: value,
           subject: subject,
           locked: locked,
           unchanged: 0,
           notices: notices
         })}
      end
    end
  end

  @doc """
  Several fixes at once: what setting each `{field, value}` across the level
  would write, with every file written once for all of its fields. A plan
  as from `plan/4`, with `fields` (`[field]`) in place of `field` and
  `value`; `create_many/3` records it.
  """
  def plan_many(%Scope{} = scope, subject, [_ | _] = fixes) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, level, releases} <- releases(subject),
         {:ok, fixes} <- parse_fixes(level, fixes) do
      locks = releases |> Enum.map(& &1.id) |> Locks.for_releases()
      files = files(level, subject, releases)

      {wanted, locked} =
        Enum.reduce(fixes, {%{}, 0}, fn {field, value}, acc ->
          files
          |> for_field(field)
          |> Enum.reduce(acc, fn file, {wanted, locked} ->
            current = Tagging.file_values(file)

            cond do
              Tagging.same_value?(current[field], value) -> {wanted, locked}
              locked?(locks, file, field) -> {wanted, locked + 1}
              true -> {add_change(wanted, file, current, field, value), locked}
            end
          end)
        end)

      if wanted == %{} do
        {:error, :unchanged}
      else
        entries =
          wanted
          |> Map.values()
          |> Enum.map(fn {file, current, changes} ->
            Tagging.build_entry(file, current, changes)
          end)
          |> Enum.sort_by(& &1.file.relative_path)

        plan = Tagging.split_writable(entries)

        notices =
          if locked > 0,
            do: plan.notices ++ ["#{locked} locked value(s) are kept as they are."],
            else: plan.notices

        {:ok,
         Map.merge(plan, %{
           fields: Enum.map(fixes, &elem(&1, 0)),
           subject: subject,
           locked: locked,
           unchanged: 0,
           notices: notices
         })}
      end
    end
  end

  defp add_change(wanted, file, current, field, value) do
    Map.update(
      wanted,
      file.id,
      {file, current, %{field => value}},
      fn {file, current, changes} -> {file, current, Map.put(changes, field, value)} end
    )
  end

  defp parse_fixes(level, fixes) do
    Enum.reduce_while(fixes, {:ok, []}, fn {field, value}, {:ok, acc} ->
      with true <- field in fields(level) || {:error, :not_a_field},
           {:ok, value} <- parse(field, value) do
        {:cont, {:ok, acc ++ [{field, value}]}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @doc "Records approved fixes from `plan_many/3` as one Tag Change and queues writing it."
  def create_many(%Scope{} = scope, subject, plan) do
    {artist_id, release_id, label} = owner(subject)
    names = Enum.map_join(plan.fields, ", ", &Fields.label/1)

    Tagging.record_change(scope, plan,
      kind: :bulk_edit,
      summary: "#{String.capitalize(names)} set on #{label}",
      artist_id: artist_id,
      release_id: release_id,
      details: %{
        "fields" => Enum.map(plan.fields, &to_string/1),
        "subject" => subject_detail(subject)
      },
      label: label
    )
  end

  @doc "Records an approved fix as one Tag Change and queues writing it."
  def create(%Scope{} = scope, subject, plan) do
    shown = Fields.shown(plan.field, plan.value) || "empty"
    {artist_id, release_id, label} = owner(subject)

    Tagging.record_change(scope, plan,
      kind: :bulk_edit,
      summary: "#{String.capitalize(Fields.label(plan.field))} set to #{shown} on #{label}",
      artist_id: artist_id,
      release_id: release_id,
      details: %{"field" => to_string(plan.field), "subject" => subject_detail(subject)},
      label: label
    )
  end

  ## Reading

  defp releases({:artist, id}),
    do: {:ok, :artist, Repo.all(from r in Release, where: r.artist_id == ^id)}

  defp releases({:album, id}),
    do: {:ok, :album, Repo.all(from r in Release, where: r.release_group_id == ^id)}

  defp releases({:release, id}) do
    case Repo.get(Release, id) do
      nil -> {:error, :not_found}
      release -> {:ok, :release, [release]}
    end
  end

  defp releases(_subject), do: {:error, :not_found}

  # Present files on the Releases, each with whether its Track's credit
  # is the level's own: an Artist's credit fields are read and fixed only
  # on Tracks credited to them, so a guest's name is never "wrong".
  defp files(level, subject, releases) do
    ids = Enum.map(releases, & &1.id)

    files =
      Repo.all(
        from f in AudioFile,
          join: t in Track,
          on: f.track_id == t.id,
          where: t.release_id in ^ids and is_nil(f.missing_since),
          preload: [:storage_root, :track]
      )

    case {level, subject} do
      {:artist, {:artist, artist_id}} -> Enum.map(files, &{&1, &1.track.artist_id == artist_id})
      _ -> Enum.map(files, &{&1, true})
    end
  end

  # The files a field is read and fixed on.
  defp for_field(files, field) when field in @track_fields,
    do: for({file, true} <- files, do: file)

  defp for_field(files, _field), do: Enum.map(files, &elem(&1, 0))

  defp values(files, field) do
    files
    |> for_field(field)
    |> Enum.group_by(&Fields.shown(field, Tagging.file_values(&1)[field]))
    |> Enum.map(fn {value, files} ->
      %{
        value: value,
        files: length(files),
        releases: files |> Enum.map(& &1.track.release_id) |> Enum.uniq() |> length()
      }
    end)
    |> Enum.sort_by(&{is_nil(&1.value), -&1.files})
  end

  # Per field, how far Tag Changes still being written on these files
  # have got: a file is done once it's written, or found unwritable.
  defp writing(files) do
    ids = Enum.map(files, &elem(&1, 0).id)

    Repo.all(
      from f in TagChangeFile,
        join: c in assoc(f, :tag_change),
        where: c.status in [:pending, :running] and f.audio_file_id in ^ids,
        select: {f.changes, f.status}
    )
    |> Enum.reduce(%{}, fn {changes, status}, acc ->
      done = if status == :pending, do: 0, else: 1

      for key <- Map.keys(changes || %{}), reduce: acc do
        acc ->
          Map.update(
            acc,
            key,
            %{done: done, total: 1},
            &%{done: &1.done + done, total: &1.total + 1}
          )
      end
    end)
  end

  # What linked sources say of each field, Release by Release.
  defp sources(releases) do
    for release <- releases,
        release = Repo.preload(release, tracks: :audio_files),
        suggestion <-
          Cantella.Suggestions.for_release(release) ++
            Enum.flat_map(Cantella.Suggestions.tracks_for_release(release), & &1.changes),
        suggestion.kind in [:gap, :differs],
        value = Fields.shown(suggestion.field, suggestion.theirs),
        value != nil do
      {suggestion.field, value, release.id}
    end
    |> Enum.group_by(&elem(&1, 0), &{elem(&1, 1), elem(&1, 2)})
    |> Map.new(fn {field, pairs} ->
      {field,
       pairs
       |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
       |> Enum.map(fn {value, ids} -> %{value: value, releases: length(Enum.uniq(ids))} end)
       |> Enum.sort_by(&(-&1.releases))}
    end)
  end

  ## Fixing

  defp locked?(locks, file, field) do
    %{release: release, tracks: tracks} =
      Map.get(locks, file.track.release_id, %{release: %{}, tracks: %{}})

    Map.has_key?(release, field) or Map.has_key?(tracks[file.track_id] || %{}, field)
  end

  # Values as the tag writer takes them, from what people type.
  defp parse(:genre, text) do
    case text
         |> to_string()
         |> String.split(",")
         |> Enum.map(&String.trim/1)
         |> Enum.reject(&(&1 == "")) do
      [] -> {:error, :empty}
      genres -> {:ok, genres}
    end
  end

  defp parse(:compilation, value), do: {:ok, value in [true, "true", "Yes"]}

  defp parse(_field, text) do
    case String.trim(to_string(text || "")) do
      "" -> {:error, :empty}
      value -> {:ok, value}
    end
  end

  defp owner({:artist, id}) do
    artist = Repo.get!(Artist, id)
    {artist.id, nil, artist.name}
  end

  defp owner({:album, id}) do
    group = Repo.get!(ReleaseGroup, id)
    {group.artist_id, nil, group.title}
  end

  defp owner({:release, id}) do
    release = Repo.get!(Release, id)
    {nil, release.id, release.title}
  end

  defp subject_detail({level, id}), do: %{"level" => to_string(level), "id" => id}
end
