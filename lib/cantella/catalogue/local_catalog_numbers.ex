defmodule Cantella.Catalogue.LocalCatalogNumbers do
  @moduledoc """
  What a Release's own files say about its catalogue number outside the
  catalogue number tag: their folder and file names, their comments and
  their Rip Logs' names. These are free text, so they're only ever asked
  whether they mention a number someone else gave.
  """

  import Ecto.Query

  alias Cantella.Catalogue.{TagFields, Track}
  alias Cantella.Library.AudioFile
  alias Cantella.Repo
  alias Cantella.RipLogs.Log

  @doc "Releases' local texts: `%{release_id => [text]}`."
  def for_releases(release_ids) do
    files =
      Repo.all(
        from f in AudioFile,
          join: t in Track,
          on: f.track_id == t.id,
          where: t.release_id in ^release_ids and is_nil(f.missing_since),
          select: {t.release_id, f.relative_path, f.tags}
      )

    logs =
      Repo.all(from l in Log, where: l.release_id in ^release_ids, select: {l.release_id, l.path})

    logs = Enum.group_by(logs, &elem(&1, 0), &elem(&1, 1))

    files
    |> Enum.group_by(&elem(&1, 0), fn {_id, path, tags} ->
      {path, TagFields.extract(tags || %{}).comment}
    end)
    |> Map.new(fn {id, files} -> {id, texts(files, Map.get(logs, id, []))} end)
  end

  @doc """
  The local texts of one Release already read: its files as `{path,
  comment}`, and its Rip Logs' paths.
  """
  def texts(files, log_paths) do
    files
    |> Enum.flat_map(&Tuple.to_list/1)
    |> Enum.concat(log_paths)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  @doc "One Release's local texts."
  def for_release(release_id), do: Map.get(for_releases([release_id]), release_id, [])

  @doc """
  Whether any text holds the catalogue number, however it's spaced or
  punctuated. Part of a longer number doesn't count, nor does anything
  too short or plain (a year, "CD1") to be told apart from other text.
  """
  def mentions?(_texts, nil), do: false

  def mentions?(texts, catalog_number) do
    plain = String.replace(catalog_number, ~r/[^\p{L}\p{N}]/u, "")

    if distinctive?(plain) do
      pattern = pattern(plain)
      Enum.any?(texts, &Regex.match?(pattern, &1))
    else
      false
    end
  end

  defp distinctive?(plain) do
    String.length(plain) >= 5 and String.match?(plain, ~r/\p{N}/u) and
      (String.match?(plain, ~r/\p{L}/u) or String.length(plain) >= 8)
  end

  defp pattern(plain) do
    body = plain |> String.graphemes() |> Enum.map_join("[\\s._／-]*", &Regex.escape/1)

    Regex.compile!("(?<![\\p{L}\\p{N}])" <> body <> "(?![\\p{L}\\p{N}]|[._／-]\\p{N})", "iu")
  end
end
