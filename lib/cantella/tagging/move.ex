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
  alias Cantella.Library.{AudioFile, FileType, StorageRoot}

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
    * `:disc`: put the moved tracks on this disc, or nil to keep theirs; or
      a map of each disc they're on now to the disc it becomes (a disc left
      out keeps its number)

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
            changes = changes(current, destination.values, disc_for(disc, track.disc_number)),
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

  @doc """
  The folders holding files that are in no album, to add to `release`:
  `%{id, root, folder, count, disc}`, those nearest the Release's own
  folder first. `disc` is the number the folder's name gives, or nil.
  `search: "words"` keeps folders whose path has every word.
  """
  def loose_folders(%Scope{} = scope, %Release{} = release, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      home =
        release.tracks
        |> Enum.flat_map(& &1.audio_files)
        |> Enum.map(&Path.split(Path.dirname(&1.relative_path)))

      words = (opts[:search] || "") |> String.downcase() |> String.split()

      folders =
        loose_files()
        |> select([f, r], {f.storage_root_id, r.name, f.relative_path})
        |> Repo.all()
        |> Enum.group_by(fn {root_id, name, path} -> {root_id, name, Path.dirname(path)} end)
        |> Enum.map(fn {{root_id, name, folder}, files} ->
          %{
            id: folder_id(root_id, folder),
            root: name,
            folder: folder,
            count: length(files),
            disc: folder_disc(folder)
          }
        end)
        |> Enum.filter(fn %{folder: folder} ->
          Enum.all?(words, &String.contains?(String.downcase(folder), &1))
        end)
        |> Enum.sort_by(&{-closeness(&1.folder, home), &1.folder})

      {:ok, folders}
    end
  end

  @doc """
  What adding a folder of files in no album to `release` would write, to
  preview before `add/3`: the same album details a move writes, plus the
  track artist, original date, release type and genre where a file has
  none. `params` are `:folder` (a `loose_folders/3` id) and `:disc`.
  """
  def plan_add(%Scope{} = scope, %Release{} = release, params) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, destination} <- destination(scope, {:release, release.id}),
         {:ok, editor} <- Tagging.editor(scope, release.id) do
      disc = params[:disc]
      fill = fill_values(editor, destination)

      entries =
        for file <- folder_files(params[:folder]),
            current = Tagging.file_values(file),
            changes = added(file, current, destination.values, fill, disc),
            changes != %{},
            do: Tagging.build_entry(file, current, changes)

      plan = Tagging.split_writable(entries)
      positions = Enum.map(folder_files(params[:folder]), &position(&1, disc))
      {clashes, copies} = positions(destination, positions, nil)

      {:ok,
       Map.merge(plan, %{
         summary:
           "Added #{files_text(length(positions))} to #{destination.values.album}" <>
             if(disc, do: " as disc #{disc}", else: ""),
         unchanged: 0,
         edited: @written,
         blocked: if(positions == [], do: "Choose a folder to add."),
         destination: %{id: release.id, title: destination.values.album},
         file_ids: Enum.map(folder_files(params[:folder]), & &1.id),
         warnings:
           clash_warning(clashes) ++
             number_warning(positions) ++ key_warning(destination, entries),
         notices: plan.notices ++ copies_notice(copies) ++ title_notice(positions)
       })}
    end
  end

  @doc "Records approved additions as a Tag Change and queues writing them."
  def add(%Scope{} = scope, %Release{} = release, %{blocked: nil} = plan) do
    Tagging.record_change(scope, plan,
      kind: :add_files,
      summary: plan.summary,
      release_id: release.id,
      details: %{"file_ids" => plan.file_ids},
      label: release.title
    )
  end

  # Files read, present and in no album.
  defp loose_files do
    from f in AudioFile,
      join: r in StorageRoot,
      on: r.id == f.storage_root_id,
      where:
        is_nil(f.track_id) and is_nil(f.missing_since) and not is_nil(f.catalogued_at) and
          is_nil(r.detached_at)
  end

  defp folder_id(root_id, folder), do: Base.url_encode64("#{root_id}\n#{folder}", padding: false)

  defp folder_files(id) do
    with {:ok, decoded} <- Base.url_decode64(id || "", padding: false),
         [root_id, folder] <- String.split(decoded, "\n", parts: 2),
         {:ok, root_id} <- Ecto.UUID.cast(root_id) do
      loose_files()
      |> where([f], f.storage_root_id == ^root_id)
      |> order_by([f], f.relative_path)
      |> Repo.all()
      |> Enum.filter(&(Path.dirname(&1.relative_path) == folder))
    else
      _ -> []
    end
  end

  # "CD4/1" and "Disc 2" name their disc.
  defp folder_disc(folder) do
    case Regex.scan(~r{(?:^|[/ _\-\(\[])(?:cd|dis[ck])\s*0*([1-9]\d?)(?!\d)}i, folder) do
      [] -> nil
      found -> found |> List.last() |> List.last() |> String.to_integer()
    end
  end

  # How many leading folders it shares with the Release's files, at best.
  defp closeness(folder, home) do
    parts = Path.split(folder)

    home
    |> Enum.map(fn other ->
      parts |> Enum.zip(other) |> Enum.take_while(fn {a, b} -> a == b end) |> length()
    end)
    |> Enum.max(fn -> 0 end)
  end

  # Values copied only where a file says nothing.
  defp fill_values(editor, destination) do
    %{
      artist: destination.values.album_artist,
      original_date: editor.values.original_date.value,
      release_type: editor.values.release_type.value,
      genre: editor.values.genre.value
    }
  end

  defp added(file, current, values, fill, disc) do
    current
    |> changes(values, disc)
    |> Map.merge(
      for {field, value} <- fill,
          value not in [nil, "", []],
          Tagging.same_value?(current[field], nil),
          into: %{},
          do: {field, value}
    )
    |> numbered(file, current)
  end

  # A file with no track number takes the one its name starts with.
  defp numbered(changes, file, %{track: {nil, total}}) do
    case name_number(file) do
      nil -> changes
      n -> Map.put(changes, :track, {n, total})
    end
  end

  defp numbered(changes, _file, _current), do: changes

  defp name_number(file) do
    case Regex.run(~r/^\s*0*([1-9]\d{0,2})(?!\d)/, Path.basename(file.relative_path)) do
      [_, n] -> String.to_integer(n)
      nil -> nil
    end
  end

  # Where a file would sit, shaped as a Track for `positions/3`.
  defp position(file, disc) do
    current = Tagging.file_values(file)
    {number, _} = current.track
    {own_disc, _} = current.disc

    %{
      disc_number: disc || own_disc || 1,
      track_number: number || name_number(file),
      title: current.title || Path.rootname(Path.basename(file.relative_path)),
      titled?: current.title != nil
    }
  end

  defp number_warning(positions) do
    case Enum.count(positions, &is_nil(&1.track_number)) do
      0 -> []
      n -> ["No track number for #{files_text(n)}, so their order isn't known"]
    end
  end

  defp title_notice(positions) do
    case Enum.count(positions, &(not &1.titled?)) do
      0 -> []
      n -> ["#{files_text(n)} without a title will show the file name until you add one"]
    end
  end

  defp files_text(1), do: "1 file"
  defp files_text(n), do: "#{n} files"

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

  # The disc one Track goes on: the one disc given, its own disc's entry in
  # a map, or nil to keep it.
  defp disc_for(disc, _own) when is_integer(disc), do: disc
  defp disc_for(%{} = discs, own), do: Map.get(discs, own || 1)
  defp disc_for(_none, _own), do: nil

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
      case taken[{disc_for(disc, track.disc_number) || track.disc_number, track.track_number}] do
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
