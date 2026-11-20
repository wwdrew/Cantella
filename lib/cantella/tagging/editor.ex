defmodule Cantella.Tagging.Editor do
  @moduledoc false
  # What the Release editor shows: field values, variants, and other tags.

  alias Cantella.{Authorization, Catalogue}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release
  alias Cantella.Library.FileType
  alias Cantella.Tagging.{Fields, Profile}

  @doc """
  What the editor shows for a Release: each field's value from the best
  Copy, with every distinct value and the files holding it (more than one
  means Mixed); the same per Track; and the tags Cantella doesn't edit.
  """
  def editor(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, release} <- Catalogue.get_release(scope, release_id) do
      files = present_files(release)

      tracks =
        Enum.map(release.tracks, fn track ->
          %{track: track, values: field_values(present(track.audio_files), Fields.track_fields())}
        end)

      {:ok,
       %{
         release: release,
         values: field_values(files, Fields.release_fields() ++ Fields.id_fields()),
         tracks: tracks,
         other_tags: other_tags(files)
       }}
    end
  end

  @doc """
  A Release's field values as its files hold them: `field => %{value,
  variants}`, with more than one variant meaning the files differ. The
  Release must have its Tracks and their Audio Files loaded.
  """
  def release_values(%Release{} = release),
    do: field_values(present_files(release), Fields.release_fields() ++ Fields.id_fields())

  # field => %{value: best Copy's value, variants: [{value, [files]}]}
  defp field_values(files, fields) do
    best = best_first(files)

    Map.new(fields, fn field ->
      variants =
        best
        |> Enum.group_by(&Fields.shown(field, Fields.file_values(&1)[field]))
        |> Enum.map(fn {_shown, files} -> {Fields.file_values(hd(files))[field], files} end)
        |> Enum.sort_by(fn {_value, files} -> Enum.find_index(best, &(&1 == hd(files))) end)

      value = if best == [], do: nil, else: Fields.file_values(hd(best))[field]
      {field, %{value: value, variants: variants}}
    end)
  end

  defp other_tags(files) do
    files
    |> Enum.flat_map(fn file ->
      tag_format = Profile.tag_format(file.format)

      for {key, values} <- file.tags || %{}, not Profile.editable_key?(tag_format, key) do
        {key, Enum.join(values, "; "), file}
      end
    end)
    |> Enum.group_by(fn {key, _value, _file} -> String.upcase(key) end)
    |> Enum.map(fn {_upper, entries} ->
      {key, _, _} = hd(entries)

      values =
        entries
        |> Enum.group_by(&elem(&1, 1), &elem(&1, 2))
        |> Enum.map(fn {value, files} -> %{value: value, files: length(files)} end)
        |> Enum.sort_by(&(-&1.files))

      %{key: key, values: values}
    end)
    |> Enum.sort_by(&String.downcase(&1.key))
  end

  @doc false
  def present_files(release),
    do: for(track <- release.tracks, file <- present(track.audio_files), do: file)

  @doc false
  def present(files), do: Enum.reject(files, & &1.missing_since)

  @doc false
  def best_first(files) do
    order =
      files
      |> Enum.map(&{FileType.of(&1), &1.bitrate})
      |> FileType.sort()
      |> Enum.with_index()
      |> Map.new()

    Enum.sort_by(files, &order[FileType.of(&1)])
  end
end
