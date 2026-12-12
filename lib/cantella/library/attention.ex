defmodule Cantella.Library.Attention do
  @moduledoc """
  Library health queries: Audio File lists, Overview totals, and Needs-attention filters.

  Storage Roots and scanning stay in `Cantella.Library`. Callers can use this
  module directly or `Library.list_audio_files/2` and `Library.overview/1`,
  which delegate here.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Library.{AudioFile, FileHistory, Roots, StorageRoot}

  @doc """
  A page of Audio Files across all Storage Roots, by root then path.

  `filter: :missing` keeps only missing Audio Files; `filter: :unreadable`
  only those whose details couldn't be read; `filter: :no_snapshot` only
  those without a Tag Snapshot; `filter: :audio_changed` only those whose
  audio changed and haven't been reviewed; `filter: :possible_moves` only
  those that may be a missing file moved, for a User to decide;
  `filter: :duplicates` only Duplicates, files of a Track held more than
  once as the same file type; `filter: :not_in_album` only files placed in
  no album. `search: "words"` keeps those whose path has
  every word.
  """
  def list_audio_files(%Scope{} = scope, opts \\ []) do
    per_page = Keyword.get(opts, :per_page, 50)
    query = filter_audio_files(Keyword.get(opts, :filter)) |> matching(opts[:search])

    with :ok <- Authorization.authorize(scope, :view_library) do
      total = Repo.aggregate(query, :count)
      total_pages = max(div(total + per_page - 1, per_page), 1)
      page = opts |> Keyword.get(:page, 1) |> max(1) |> min(total_pages)

      entries =
        Repo.all(
          from f in query,
            join: r in assoc(f, :storage_root),
            order_by: [r.name, f.relative_path],
            offset: ^((page - 1) * per_page),
            limit: ^per_page,
            preload: [storage_root: r]
        )

      {:ok, %{entries: entries, page: page, total_pages: total_pages, total: total}}
    end
  end

  # Every word of the search is somewhere in the path, in any case.
  defp matching(query, nil), do: query

  defp matching(query, search) do
    search
    |> String.split()
    |> Enum.reduce(query, fn word, query ->
      like = "%" <> String.replace(word, ["\\", "%", "_"], &("\\" <> &1)) <> "%"
      where(query, [f], ilike(f.relative_path, ^like))
    end)
  end

  @attention_filters [
    :missing,
    :unreadable,
    :audio_changed,
    :damaged_audio,
    :no_snapshot,
    :possible_moves,
    :duplicates,
    :misplaced,
    :not_in_album
  ]

  # Files of removed Storage Roots are left out everywhere: removing a root
  # was deliberate, so its files don't need attention.
  defp filter_audio_files(nil) do
    from f in AudioFile,
      as: :file,
      where:
        exists(from r in Roots.attached_roots(), where: r.id == parent_as(:file).storage_root_id)
  end

  defp filter_audio_files(:missing),
    do: where(filter_audio_files(nil), [f], not is_nil(f.missing_since) and is_nil(f.recycled_at))

  defp filter_audio_files(:unreadable) do
    where(
      filter_audio_files(nil),
      [f],
      is_nil(f.missing_since) and not is_nil(f.inspection_error)
    )
  end

  defp filter_audio_files(:damaged_audio) do
    where(
      filter_audio_files(nil),
      [f],
      is_nil(f.missing_since) and not is_nil(f.integrity_problem)
    )
  end

  defp filter_audio_files(:audio_changed) do
    where(
      filter_audio_files(nil),
      [f],
      is_nil(f.missing_since) and not is_nil(f.audio_changed_at)
    )
  end

  # Present files of a Track that has another present file of the same type
  # (FileType): same format and codec, and for lossless files the same
  # resolution. Copies in other formats or qualities don't count.
  defp filter_audio_files(:duplicates) do
    from f in filter_audio_files(nil),
      where:
        is_nil(f.missing_since) and not is_nil(f.track_id) and
          exists(
            from d in AudioFile,
              where:
                d.track_id == parent_as(:file).track_id and d.id != parent_as(:file).id and
                  is_nil(d.missing_since) and d.format == parent_as(:file).format and
                  fragment("? IS NOT DISTINCT FROM ?", d.codec, parent_as(:file).codec) and
                  (fragment("? <> 'flac' AND ? IS DISTINCT FROM 'alac'", d.format, d.codec) or
                     (fragment(
                        "? IS NOT DISTINCT FROM ?",
                        d.bit_depth,
                        parent_as(:file).bit_depth
                      ) and
                        fragment(
                          "? IS NOT DISTINCT FROM ?",
                          d.sample_rate,
                          parent_as(:file).sample_rate
                        )))
          )
  end

  # Present files in a library that doesn't hold their kind (#132):
  # lossy files in a Lossless library, lossless ones in a Lossy one.
  # FLAC, and ALAC in an M4A, are lossless.
  defp filter_audio_files(:misplaced) do
    from f in filter_audio_files(nil),
      join: r in StorageRoot,
      on: r.id == f.storage_root_id,
      where:
        is_nil(f.missing_since) and
          ((r.holds == "lossless" and
              not (f.format in [:flac, :wav, :aiff, :wv] or
                     (f.format == :m4a and f.codec == "alac"))) or
             (r.holds == "lossy" and
                (f.format in [:flac, :wav, :aiff, :wv] or
                   (f.format == :m4a and f.codec == "alac"))))
  end

  # Present, readable files the catalogue placed in no album (#206): they
  # have no album tag, and no cue sheet beside them to give one.
  defp filter_audio_files(:not_in_album) do
    where(
      filter_audio_files(nil),
      [f],
      is_nil(f.missing_since) and is_nil(f.recycled_at) and is_nil(f.inspection_error) and
        not is_nil(f.catalogued_at) and is_nil(f.track_id)
    )
  end

  defp filter_audio_files(:possible_moves) do
    from f in filter_audio_files(nil),
      where: f.id in subquery(select(FileHistory.possible_moves(), [m], m.id))
  end

  defp filter_audio_files(:no_snapshot) do
    where(
      filter_audio_files(nil),
      [f],
      is_nil(f.missing_since) and not is_nil(f.snapshot_error)
    )
  end

  @doc """
  What the library holds, for the Overview. Totals count only Audio Files
  that are present; missing ones are counted separately. `examples` holds
  up to three Audio Files for each kind of problem, so the Overview can
  link straight to them.
  """
  def overview(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      present = from f in AudioFile, where: is_nil(f.missing_since)

      totals =
        Repo.one(
          from f in present,
            select: %{
              audio_files: count(f.id),
              duration_ms: type(coalesce(sum(f.duration_ms), 0), :integer),
              size: type(coalesce(sum(f.size), 0), :integer),
              unreadable: filter(count(f.id), not is_nil(f.inspection_error)),
              no_snapshot: filter(count(f.id), not is_nil(f.snapshot_error)),
              audio_changed: filter(count(f.id), not is_nil(f.audio_changed_at)),
              with_artwork: filter(count(f.id), fragment("cardinality(?) > 0", f.pictures))
            }
        )

      formats =
        Repo.all(
          from f in present,
            group_by: f.format,
            order_by: [desc: count(f.id), asc: f.format],
            select: {f.format, count(f.id)}
        )

      {:ok,
       Map.merge(totals, %{
         missing: Repo.aggregate(filter_audio_files(:missing), :count),
         damaged_audio: Repo.aggregate(filter_audio_files(:damaged_audio), :count),
         possible_moves: Repo.aggregate(filter_audio_files(:possible_moves), :count),
         duplicates: Repo.aggregate(filter_audio_files(:duplicates), :count),
         misplaced: Repo.aggregate(filter_audio_files(:misplaced), :count),
         not_in_album: Repo.aggregate(filter_audio_files(:not_in_album), :count),
         storage_roots: Repo.aggregate(Roots.attached_roots(), :count),
         formats: formats,
         families: families(present),
         examples: Map.new(@attention_filters, &{&1, examples(&1)})
       })}
    end
  end

  # How many present files are lossless at CD quality, lossy, or lossless
  # above CD quality (#169), for the Overview's format mix.
  defp families(present) do
    Repo.all(
      from f in present,
        group_by: [f.format, f.codec, f.bit_depth, f.sample_rate],
        select:
          {%{
             format: f.format,
             codec: f.codec,
             bit_depth: f.bit_depth,
             sample_rate: f.sample_rate
           }, count(f.id)}
    )
    |> Enum.reduce(%{lossless: 0, lossy: 0, hires: 0}, fn {file, n}, acc ->
      type = Cantella.Library.FileType.of(file)

      family =
        cond do
          !type.lossless -> :lossy
          Cantella.Library.FileType.cd_quality?(type) -> :lossless
          true -> :hires
        end

      Map.update!(acc, family, &(&1 + n))
    end)
  end

  @doc "A Release's Duplicates: files of a Track held more than once as one type."
  def duplicates_of(release_id) do
    Repo.all(
      from f in filter_audio_files(:duplicates),
        join: t in Cantella.Catalogue.Track,
        on: t.id == f.track_id,
        where: t.release_id == ^release_id,
        order_by: [t.disc_number, t.track_number, f.relative_path]
    )
  end

  @doc """
  Files beside a Release's own, in the same folders, that couldn't be read
  (#206): a damaged or cut-short track the album is quietly missing.
  """
  def damaged_beside(release_id) do
    folders =
      from f in AudioFile,
        join: t in Cantella.Catalogue.Track,
        on: t.id == f.track_id,
        where: t.release_id == ^release_id and is_nil(f.missing_since),
        distinct: true,
        select: %{
          root: f.storage_root_id,
          dir: fragment("regexp_replace(?, '/[^/]*$', '')", f.relative_path)
        }

    Repo.all(
      from f in AudioFile,
        join: d in subquery(folders),
        on:
          d.root == f.storage_root_id and
            d.dir == fragment("regexp_replace(?, '/[^/]*$', '')", f.relative_path),
        where:
          (not is_nil(f.inspection_error) or not is_nil(f.integrity_problem)) and
            is_nil(f.missing_since) and is_nil(f.recycled_at),
        order_by: f.relative_path
    )
  end

  @doc """
  Why a file is in no album, in plain words: it has no tags at all, or
  tags but no album tag.
  """
  def not_in_album_reason(%AudioFile{tags: tags}) when tags in [nil, %{}],
    do: "No tags at all"

  def not_in_album_reason(%AudioFile{}), do: "No album tag"

  defp examples(filter) do
    Repo.all(
      from f in filter_audio_files(filter),
        join: r in assoc(f, :storage_root),
        order_by: [r.name, f.relative_path],
        limit: 3,
        preload: [storage_root: r]
    )
  end
end
