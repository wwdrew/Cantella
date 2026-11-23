defmodule Cantella.Tagging.ValueRows do
  @moduledoc """
  The rows the Release and file pages show for each editable field: its
  value, whether the files disagree, where it came from, and its lock
  (#150), with what it is now when a locked value has since changed.
  """

  alias Cantella.Catalogue.Track
  alias Cantella.Library.AudioFile
  alias Cantella.Repo
  alias Cantella.Tagging.{Editor, Fields, Locks, Provenance}

  @doc "A Release's own fields, across the files it holds."
  def for_release(release) do
    values = Editor.release_values(release)
    locks = Locks.for_release(release.id).release

    provenance =
      for(track <- release.tracks, file <- track.audio_files, !file.missing_since, do: file.id)
      |> Provenance.for_files()
      |> Provenance.latest()

    for field <- Locks.release_fields() do
      %{value: value, variants: variants} = values[field]
      lock = locks[field]

      row(field, Fields.shown(field, value), length(variants) > 1, provenance, lock,
        now: Locks.shown(field, values[field])
      )
    end
  end

  @doc "The Track fields of one Audio File; none when it isn't on a Track."
  def for_file(%AudioFile{track_id: nil}), do: []

  def for_file(%AudioFile{} = file) do
    case Repo.get(Track, file.track_id) do
      nil ->
        []

      track ->
        track = Repo.preload(track, :audio_files)
        values = Fields.file_values(file)
        provenance = Provenance.for_files([file.id])[file.id] || %{}
        locks = Locks.for_release(track.release_id).tracks[track.id] || %{}

        for field <- Locks.track_fields() do
          row(field, Fields.shown(field, values[field]), false, provenance, locks[field],
            now: Locks.track_value(track, field)
          )
        end
    end
  end

  defp row(field, value, mixed, provenance, lock, now: now) do
    %{
      field: field,
      value: value,
      mixed: mixed,
      entry: provenance[to_string(field)],
      lock: lock,
      changed: if(lock && lock.value != now, do: now)
    }
  end
end
