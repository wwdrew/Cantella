defmodule Cantella.Tagging.Move do
  @moduledoc """
  Moving tracks to another Release (ADR-0009): merging a Release into
  another (every track), splitting tracks off into a new Release, or moving
  some across. Grouping follows the tags, so the fix is written to them:
  the moved files get the destination's album, album artist, release date
  and compilation flag, and its release-level MusicBrainz IDs (or lose
  theirs when it has none). Track titles, track artists and track-level
  IDs stay as they are.

  An optional disc number puts the moved tracks on that disc. Where moved
  tracks would share a position with different tracks, the preview warns
  rather than guessing; tracks matching one already there become Copies.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, Repo, Tagging}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Release, TagFields}
  alias Cantella.Library.FileType

  # Edition details follow an existing Release; a new one keeps the files'.
  @written [:album, :album_artist, :date, :compilation] ++
             Tagging.id_fields() ++ TagFields.edition_fields()

  @doc """
  What moving `source`'s tracks would do, to preview before `create/3`.

  `params`:

    * `:track_ids`: the Tracks to move (every one of them is a merge)
    * `:file_type`: only move files of this `FileType`, or nil for all
    * `:destination`: `{:release, id}`, or `{:new, %{album:, album_artist:,
      date:}}` for a new Release
    * `:disc`: put the moved tracks on this disc, or nil to keep theirs

  The plan adds `summary`, `merge` (every track into an existing Release),
  `warnings`, `blocked` (why it can't be written, or nil), `joins` (an
  existing Release a new one would join, or nil) and `destination`
  (`%{id, title}`, id nil for a new Release).
  """
  def plan(%Scope{} = scope, %Release{} = source, params) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, destination} <- destination(scope, params.destination) do
      tracks = Enum.filter(source.tracks, &(&1.id in params.track_ids))
      disc = params[:disc]

      entries =
        for track <- tracks,
            file <- track.audio_files,
            is_nil(file.missing_since),
            is_nil(params[:file_type]) or FileType.of(file) == params.file_type,
            current = Tagging.file_values(file),
            changes = changes(current, destination.values, disc),
            changes != %{},
            do: Tagging.build_entry(file, current, changes)

      moving = Enum.count(tracks, fn t -> Enum.any?(t.audio_files, &is_nil(&1.missing_since)) end)
      plan = Tagging.split_writable(Enum.sort_by(entries, & &1.file.relative_path))
      {blocked, joins} = collision(source, destination)
      {clashes, copies} = positions(destination, tracks, disc)

      merge =
        destination.id != nil and length(tracks) == length(source.tracks) and
          is_nil(params[:file_type])

      {:ok,
       Map.merge(plan, %{
         summary: summary(source, destination, tracks, params[:file_type], merge),
         merge: merge,
         unchanged: 0,
         edited: @written,
         blocked: blocked || if(moving == 0, do: "Choose at least one track to move."),
         joins: joins,
         destination: %{id: destination.id, title: destination.values.album},
         warnings: clash_warning(clashes) ++ key_warning(destination, entries),
         notices: plan.notices ++ copies_notice(copies) ++ id_notices(entries)
       })}
    end
  end

  @doc "Records an approved move as a Tag Change and queues writing it."
  def create(%Scope{} = scope, %Release{} = source, %{blocked: nil} = plan) do
    Tagging.record_change(scope, plan,
      kind: :move,
      summary: plan.summary,
      release_id: source.id,
      details: %{"to" => plan.destination.id, "to_title" => plan.destination.title},
      label: source.title
    )
  end

  # The destination's values, from its best Copy like the editor shows them,
  # falling back to the Release itself where its files say nothing.
  defp destination(scope, {:release, id}) do
    with {:ok, editor} <- Tagging.editor(scope, id) do
      release = editor.release
      value = &editor.values[&1].value

      {:ok,
       %{
         id: release.id,
         release: release,
         values:
           %{
             album: value.(:album) || release.title,
             album_artist: value.(:album_artist) || (release.artist && release.artist.name),
             date: value.(:date) || release.date,
             compilation: value.(:compilation) || false,
             release_mbid: value.(:release_mbid),
             release_group_mbid: value.(:release_group_mbid),
             album_artist_mbid: value.(:album_artist_mbid)
           }
           |> Map.merge(Map.new(TagFields.edition_fields(), &{&1, value.(&1)}))
       }}
    end
  end

  defp destination(_scope, {:new, new}) do
    {:ok,
     %{
       id: nil,
       release: nil,
       values: %{
         album: blank(new[:album]),
         album_artist: blank(new[:album_artist]),
         date: blank(new[:date]),
         compilation: new[:compilation] == true,
         release_mbid: nil,
         release_group_mbid: nil,
         album_artist_mbid: nil
       }
     }}
  end

  defp changes(current, values, disc) do
    changes =
      for field <- @written,
          Map.has_key?(values, field),
          not Tagging.same_value?(values[field], current[field]),
          into: %{},
          do: {field, values[field]}

    case {disc, current.disc} do
      {nil, _} ->
        changes

      {disc, {disc, _total}} ->
        changes

      # A total that can't hold the new disc number is dropped.
      {disc, {_n, total}} ->
        Map.put(changes, :disc, {disc, if(total && total >= disc, do: total)})
    end
  end

  # A new Release must not land back in the one it's split from; one that
  # matches another Release joins it, which the preview says.
  defp collision(_source, %{id: id}) when not is_nil(id), do: {nil, nil}

  defp collision(source, %{values: values}) do
    cond do
      is_nil(values.album) ->
        {"Give the new Release a title.", nil}

      is_nil(values.album_artist) ->
        {"Give the new Release an album artist.", nil}

      true ->
        case Repo.get_by(Release, grouping_key: predicted_key(values)) do
          nil ->
            {nil, nil}

          %Release{id: id} when id == source.id ->
            {"These would stay in #{source.title}. Change the title or year, e.g. " <>
               "\"#{source.title} (Remaster)\".", nil}

          release ->
            {nil, Repo.preload(release, :artist)}
        end
    end
  end

  # The grouping key files with these values get.
  defp predicted_key(values) do
    fields =
      TagFields.extract(%{})
      |> TagFields.apply_edits(%{album: values.album, date: values.date})
      |> Map.put(:release_mbid, values.release_mbid)

    Catalogue.grouping_key_for(fields, %{name_key: Catalogue.key(values.album_artist)})
  end

  # Moved tracks against the destination's: {positions taken by different
  # tracks, tracks that match one already there}.
  defp positions(%{release: nil}, _tracks, _disc), do: {0, 0}

  defp positions(%{release: release}, tracks, disc) do
    taken =
      Map.new(release.tracks, &{{&1.disc_number, &1.track_number}, Catalogue.key(&1.title)})

    tracks
    |> Enum.filter(& &1.track_number)
    |> Enum.reduce({0, 0}, fn track, {clashes, copies} ->
      case taken[{disc || track.disc_number, track.track_number}] do
        nil ->
          {clashes, copies}

        title ->
          if title == Catalogue.key(track.title),
            do: {clashes, copies + 1},
            else: {clashes + 1, copies}
      end
    end)
  end

  defp clash_warning(0), do: []

  defp clash_warning(n) do
    clashing =
      if n == 1, do: "1 track would share a position", else: "#{n} tracks would share positions"

    [clashing <> " with different tracks. Set a disc number?"]
  end

  defp copies_notice(0), do: []
  defp copies_notice(1), do: ["1 track matches one already there, so it becomes a Copy"]
  defp copies_notice(n), do: ["#{n} tracks match ones already there, so they become Copies"]

  defp id_notices(entries) do
    removed =
      Enum.count(entries, fn entry ->
        match?({old, nil} when not is_nil(old), entry.fields[:release_mbid])
      end)

    if removed > 0,
      do: [
        "Removes the MusicBrainz album ID from #{if removed == 1, do: "1 file", else: "#{removed} files"}"
      ],
      else: []
  end

  # When the destination's own files are grouped some other way than its
  # values suggest, Cantella can't promise where the files land.
  defp key_warning(%{release: nil}, _entries), do: []
  defp key_warning(_destination, []), do: []

  defp key_warning(%{release: release, values: values}, _entries) do
    if predicted_key(values) == release.grouping_key,
      do: [],
      else: [
        "#{release.title}'s files disagree about its tags, so these may not land in it. " <>
          "Check it after writing."
      ]
  end

  defp summary(source, %{values: values}, _tracks, _file_type, true),
    do: "Merged #{source.title} into #{values.album}"

  defp summary(source, %{id: nil, values: values}, tracks, file_type, false),
    do:
      "Moved #{tracks_text(tracks)}#{type_text(file_type)} from #{source.title} " <>
        "to a new Release, #{values.album}"

  defp summary(source, %{values: values}, tracks, file_type, false),
    do:
      "Moved #{tracks_text(tracks)}#{type_text(file_type)} from #{source.title} to #{values.album}"

  defp tracks_text([_]), do: "1 track"
  defp tracks_text(tracks), do: "#{length(tracks)} tracks"

  defp type_text(nil), do: ""
  defp type_text(%FileType{format: format}), do: " (#{format |> to_string() |> String.upcase()})"

  defp blank(value) when is_binary(value),
    do: if(String.trim(value) == "", do: nil, else: String.trim(value))

  defp blank(_value), do: nil

  @doc """
  The Release a Move put its files in, once written: its destination, or
  for a new Release the one its files are in now.
  """
  def landed(change) do
    change.details["to"] ||
      Repo.one(
        from f in Cantella.Tagging.TagChangeFile,
          join: a in Cantella.Library.AudioFile,
          on: a.id == f.audio_file_id,
          join: t in Cantella.Catalogue.Track,
          on: t.id == a.track_id,
          where: f.tag_change_id == ^change.id and f.status == :written,
          limit: 1,
          select: t.release_id
      )
  end
end
