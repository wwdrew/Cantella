defmodule Cantella.Tagging.Planner do
  @moduledoc false
  # Plan Release edits into per-file tag write entries.

  alias Cantella.Authorization
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release
  alias Cantella.Tagging.{Editor, Fields, Profile, Unwritten}

  @doc """
  What saving `edits` would do to each of the Release's files. Locked
  fields are left out, unless `ignore_locks: true` (putting one back).

  `edits` is `%{release: %{field => value}, tracks: %{track_id => %{field
  => value}}}` holding only the fields the Editor changed; `track` and
  `disc` take a number (or nil). Totals are worked out from the Release.
  Returns `%{files: [entry], unwritable: [entry], unchanged: count,
  notices: [text], edited: [field]}`, where an entry is `%{file, tag_format, fields:
  %{field => {old, new}}, changes, instructions}` (unwritable entries add
  a `reason`).
  """
  def plan(%Scope{} = scope, %Release{} = release, edits, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      # Locked fields stay as they are (#150), unless putting one back.
      edits =
        if opts[:ignore_locks],
          do: edits,
          else:
            Cantella.Tagging.Locks.drop_locked(
              edits,
              Cantella.Tagging.Locks.for_release(release.id)
            )

      numbering = numbering(release, edits)

      entries =
        for track <- release.tracks,
            file <- Editor.present(track.audio_files),
            entry = entry(file, track, edits, numbering),
            entry != nil,
            do: entry

      %{files: writable, unwritable: unwritable} = split_writable(entries)

      unchanged = length(Editor.present_files(release)) - length(entries)

      edited =
        Map.keys(edits.release) ++
          Enum.flat_map(edits.tracks, fn {_id, edits} -> Map.keys(edits) end)

      {:ok,
       %{
         files: writable,
         unwritable: unwritable,
         unchanged: unchanged,
         notices: notices(writable),
         edited: Enum.uniq(edited)
       }}
    end
  end

  defp entry(file, track, edits, numbering) do
    current = Fields.file_values(file)
    track_edits = Map.get(edits.tracks, track.id, %{})

    wanted =
      current
      |> Map.merge(edits.release)
      |> Map.merge(Map.drop(track_edits, [:track, :disc]))

    changed =
      for field <-
            Fields.release_fields() ++
              (Fields.track_fields() -- [:track, :disc]) ++
              Fields.id_fields() ++
              Fields.track_id_fields(),
          not Fields.same_value?(wanted[field], current[field]),
          into: %{},
          do: {field, wanted[field]}

    %{track: n, disc: disc, track_total: track_total, disc_total: disc_total} =
      numbering[track.id]

    renumbered? = n != elem(current.track, 0) or disc != elem(current.disc, 0)

    # A total the file has is kept; a missing one is only filled when the
    # Release is clearly complete, so holding part of an album never
    # rewrites "of 27" as "of 1".
    track_no = if n, do: {n, elem(current.track, 1) || track_total}, else: {nil, nil}
    disc_no = {disc, elem(current.disc, 1) || disc_total}

    # Totals are only written to files that are written anyway.
    changed =
      if changed != %{} or renumbered? do
        changed
        |> put_if_different(:track, track_no, current.track)
        |> put_if_different(:disc, disc_no, current.disc)
      else
        changed
      end

    if changed != %{}, do: build_entry(file, current, changed)
  end

  @doc false
  # What setting `changed` (field => value) means for one file, given its
  # current values.
  def build_entry(file, current, changed) do
    tag_format = Profile.tag_format(file.format)

    %{
      file: file,
      tag_format: tag_format,
      changes: changed,
      fields: Map.new(changed, fn {field, new} -> {field, {current[field], new}} end),
      instructions: Profile.instructions(tag_format, changed, file.tags)
    }
  end

  @doc false
  # Which entries can be written now, which can't and why, and the notices.
  def split_writable(entries) do
    writable_roots = entries |> Enum.map(& &1.file) |> Unwritten.writable_roots()

    {unwritable, writable} =
      entries
      |> Enum.map(&Map.put(&1, :reason, Unwritten.unwritable_reason(&1.file, writable_roots)))
      |> Enum.split_with(& &1.reason)

    %{files: writable, unwritable: unwritable, notices: notices(writable)}
  end

  defp put_if_different(changed, field, wanted, current),
    do: if(wanted == current, do: changed, else: Map.put(changed, field, wanted))

  # Each Track's track and disc number after the edits, with the totals
  # to fill in where a file has none: only for a disc numbered 1..n with
  # nothing missing, and only when the discs are numbered 1..n too.
  defp numbering(release, edits) do
    numbers =
      Map.new(release.tracks, fn track ->
        track_edits = Map.get(edits.tracks, track.id, %{})

        {track.id,
         {Map.get(track_edits, :track, track.track_number),
          Map.get(track_edits, :disc, track.disc_number) || 1}}
      end)

    by_disc = numbers |> Map.values() |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
    complete = fn ns -> Enum.sort(ns) == Enum.to_list(1..length(ns)//1) end

    track_totals =
      Map.new(by_disc, fn {disc, ns} -> {disc, if(complete.(ns), do: length(ns))} end)

    discs = Map.keys(by_disc)
    disc_total = if complete.(discs), do: length(discs)

    Map.new(numbers, fn {id, {n, disc}} ->
      {id, %{track: n, disc: disc, track_total: track_totals[disc], disc_total: disc_total}}
    end)
  end

  defp notices(entries) do
    upgrades =
      Enum.count(entries, fn %{file: file} ->
        file.format == :mp3 and is_binary(file.tag_format) and
          String.starts_with?(file.tag_format, "ID3v2.") and file.tag_format != "ID3v2.4"
      end)

    upgrade =
      if upgrades > 0,
        do: [
          "#{upgrades} MP3 #{if upgrades == 1, do: "file is", else: "files are"} upgraded to ID3v2.4"
        ],
        else: []

    upgrade ++ (entries |> Enum.flat_map(& &1.instructions.notices) |> Enum.uniq())
  end
end
