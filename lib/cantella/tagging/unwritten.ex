defmodule Cantella.Tagging.Unwritten do
  @moduledoc false
  # Unwritten Tag Changes, conflicts, and write-now / discard.

  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, Library, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Library.AudioFile
  alias Cantella.Tagging.{History, Profile, TagChange, TagChangeFile, TagWriteWorker}

  @doc """
  The Unwritten Tag Changes (and conflicts) for a Release or an Audio File,
  oldest first, each with its file and whether it could be written now.
  Never written without an Editor asking (ADR-0009).
  """
  def unwritten(release_id: release_id) do
    on_release =
      from a in AudioFile,
        join: t in Catalogue.Track,
        on: t.id == a.track_id,
        where: t.release_id == ^release_id,
        select: a.id

    unwritten_where(
      dynamic([f, c], c.release_id == ^release_id or f.audio_file_id in subquery(on_release))
    )
  end

  def unwritten(audio_file_id: file_id),
    do: unwritten_where(dynamic([f], f.audio_file_id == ^file_id))

  def unwritten(tag_change_id: change_id),
    do: unwritten_where(dynamic([f], f.tag_change_id == ^change_id))

  defp unwritten_where(condition) do
    change_files =
      Repo.all(
        from f in TagChangeFile,
          join: c in assoc(f, :tag_change),
          where: f.status in [:unwritten, :conflict],
          where: ^condition,
          order_by: f.inserted_at,
          preload: [:tag_change, audio_file: :storage_root]
      )

    writable = change_files |> Enum.map(& &1.audio_file) |> writable_roots()
    Enum.map(change_files, &%{change_file: &1, ready?: ready?(&1, writable)})
  end

  defp ready?(%TagChangeFile{status: :conflict}, _writable), do: false

  defp ready?(%TagChangeFile{audio_file: file}, writable),
    do: is_nil(unwritable_reason(file, writable))

  @doc """
  Counts for Needs attention: Unwritten Tag Changes that can't be written
  yet, ones that could be written now, and conflicts; each with a few of
  their Audio Files.
  """
  def attention do
    all =
      Repo.all(
        from f in TagChangeFile,
          where: f.status in [:unwritten, :conflict],
          preload: [audio_file: :storage_root]
      )

    writable = all |> Enum.map(& &1.audio_file) |> writable_roots()

    groups =
      Enum.group_by(all, fn
        %{status: :conflict} -> :conflicts
        change_file -> if ready?(change_file, writable), do: :ready, else: :unwritten
      end)

    Map.new([:unwritten, :ready, :conflicts], fn key ->
      files = groups |> Map.get(key, []) |> Enum.map(& &1.audio_file) |> Enum.uniq_by(& &1.id)
      {key, %{count: length(files), examples: Enum.take(files, 3)}}
    end)
  end

  @doc """
  Writes the given Unwritten Tag Changes (or conflicts, keeping the edit)
  now, as an Editor asked. Files that still can't take them stay unwritten.
  """
  def write_unwritten(%Scope{} = scope, change_file_ids) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {_, rows} =
        Repo.update_all(
          from(f in TagChangeFile,
            where: f.id in ^change_file_ids and f.status in [:unwritten, :conflict],
            select: f.tag_change_id
          ),
          set: [status: :pending, error: nil, updated_at: DateTime.utc_now()]
        )

      for change_id <- Enum.uniq(rows) do
        change = Repo.get!(TagChange, change_id) |> Repo.preload(:release)
        title = (change.release && change.release.title) || change.summary

        {:ok, _job} =
          %{tag_change_id: change.id}
          |> TagWriteWorker.new(meta: %{label: "Write tags · #{title}"})
          |> Oban.insert()

        History.broadcast(change)
      end

      Cantella.Activity.broadcast_change()
      {:ok, length(rows)}
    end
  end

  @doc """
  Drops the given Unwritten Tag Changes: the files keep the tags they have,
  and the catalogue goes back to them.
  """
  def discard(%Scope{} = scope, change_file_ids) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {_, rows} =
        Repo.update_all(
          from(f in TagChangeFile,
            where: f.id in ^change_file_ids and f.status in [:unwritten, :conflict],
            select: f.tag_change_id
          ),
          set: [status: :discarded, updated_at: DateTime.utc_now()]
        )

      for change <- Repo.all(from c in TagChange, where: c.id in ^Enum.uniq(rows)) do
        Enum.each(affected_releases(change), &Catalogue.recatalogue_release!/1)
        History.broadcast(change)
      end

      {:ok, length(rows)}
    end
  end

  @doc false
  def unwritable_reason(file, writable_roots) do
    cond do
      file.missing_since ->
        "Missing"

      is_nil(file.audio_hash) ->
        "No Tag Snapshot"

      not Profile.writable_format?(file.format) ->
        "Tag writing for #{format_label(file.format)} isn't supported yet"

      not MapSet.member?(writable_roots, file.storage_root_id) ->
        "Its Storage Root is read-only"

      true ->
        nil
    end
  end

  @doc false
  def writable_roots(files) do
    files
    |> Enum.map(& &1.storage_root_id)
    |> Enum.uniq()
    |> Enum.filter(fn id ->
      root = Library.get_storage_root(id)
      root && Library.check_storage_root(root).status == :ok
    end)
    |> MapSet.new()
  end

  defp format_label(:wv), do: "WavPack"
  defp format_label(format), do: format |> Atom.to_string() |> String.upcase()

  @doc false
  def affected_releases(change) do
    from_files =
      Repo.all(
        from f in TagChangeFile,
          join: a in AudioFile,
          on: a.id == f.audio_file_id,
          join: t in Cantella.Catalogue.Track,
          on: t.id == a.track_id,
          where: f.tag_change_id == ^change.id,
          distinct: true,
          select: t.release_id
      )

    Enum.uniq(List.wrap(change.release_id) ++ from_files)
  end
end
