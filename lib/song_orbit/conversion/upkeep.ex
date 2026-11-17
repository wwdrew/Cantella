defmodule SongOrbit.Conversion.Upkeep do
  @moduledoc """
  Keeping Copies up with their originals (#37, decision 4). Each Copy's
  latest record says what its original was when it was made:

    * `:tags`: the original's tags or cover changed since. Out of date;
      "Update Copies" brings the Copy's tags and cover into line as a
      Tag Change, without encoding again.
    * `:audio`: the original's Audio Payload changed (a better rip). Out
      of date; it's converted again, replacing the Copy in place.
    * `:settings`: made with quality settings that have changed since.
      Not a problem: converted again only when an Editor asks.
    * `:original_gone`: its original is missing or deleted. The Copy is
      left as it is.
    * `:current`: nothing to do.

  Nothing happens to a Copy by itself.
  """

  import Ecto.Query

  alias SongOrbit.{Authorization, Conversion, Repo, Tagging}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Conversion.{Converter, CopyFile, Planner, Tags}
  alias SongOrbit.Library.AudioFile
  alias SongOrbit.Tagging.Profile

  @doc """
  Every present Copy SongOrbit made, with its state: `%{record, copy,
  original, state}`, by Release then path. `:states` narrows it.
  """
  def copies(opts \\ []) do
    query =
      from c in CopyFile,
        join: f in AudioFile,
        on: f.id == c.audio_file_id,
        where: c.status == :done and is_nil(f.missing_since),
        # The latest record of each Copy.
        distinct: c.audio_file_id,
        order_by: [c.audio_file_id, desc: c.done_at],
        preload: [conversion: :release, audio_file: :storage_root, original_file: :storage_root]

    query =
      if opts[:audio_file_id],
        do: where(query, [c], c.audio_file_id == ^opts[:audio_file_id]),
        else: query

    records = Repo.all(query)

    settings = Conversion.settings()

    encoder =
      with({:ok, f} <- Conversion.ffmpeg(), do: Conversion.aac_encoder(f), else: (_ -> nil))

    records
    |> Enum.map(fn record ->
      %{
        record: record,
        copy: record.audio_file,
        original: record.original_file,
        state: state(record, settings, encoder)
      }
    end)
    |> Enum.filter(&(opts[:states] in [nil] or &1.state in opts[:states]))
    |> Enum.sort_by(
      &{&1.record.conversion.release && &1.record.conversion.release.title, &1.copy.relative_path}
    )
  end

  @doc "How many Copies are out of date, for Needs attention."
  def out_of_date_count, do: length(copies(states: [:tags, :audio]))

  @doc "The state of one Audio File as a Copy, with its record, or nil when it isn't one."
  def copy_of(audio_file_id), do: List.first(copies(audio_file_id: audio_file_id))

  defp state(record, settings, encoder) do
    original = record.original_file

    cond do
      is_nil(original) or original.missing_since ->
        :original_gone

      record.source_audio_hash && original.audio_hash != record.source_audio_hash ->
        :audio

      record.source_signature && Conversion.signature(original) != record.source_signature ->
        :tags

      record.action == :convert and settings_changed?(record.conversion, settings, encoder) ->
        :settings

      true ->
        :current
    end
  end

  # Only the settings that made this Copy's format count.
  defp settings_changed?(run, settings, encoder) do
    case run.format do
      "aac" ->
        run.encoder != encoder or run.settings["aac"][run.encoder] != settings["aac"][run.encoder]

      format ->
        run.settings[format] != settings[format]
    end
  end

  @doc """
  Update Copies: brings these Copies' tags and cover into line with their
  originals, as one Tag Change per Release. Only Copies whose state is
  `:tags`.
  """
  def update(%Scope{} = scope, record_ids) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      chosen = copies(states: [:tags]) |> Enum.filter(&(&1.record.id in record_ids))

      chosen
      |> Enum.group_by(& &1.record.conversion.release)
      |> Enum.each(fn {release, items} ->
        entries = items |> Enum.map(&entry/1) |> Enum.reject(&is_nil/1)
        plan = Tagging.split_writable(entries)

        if plan.files != [] or plan.unwritable != [] do
          title = (release && release.title) || "Copies"

          {:ok, _} =
            Tagging.record_change(scope, plan,
              kind: :copy_update,
              summary: "#{title}: Copies brought up to date",
              release_id: release && release.id,
              label: title
            )
        end
      end)

      # The records now describe the originals as they are.
      for item <- chosen do
        item.record
        |> Ecto.Changeset.change(source_signature: Conversion.signature(item.original))
        |> Repo.update!()
      end

      :ok
    end
  end

  # What to write to one Copy; nil when it already matches.
  defp entry(%{record: record, copy: copy, original: original}) do
    format = record.conversion.format
    tag_format = Profile.tag_format(copy.format)
    lossless = Planner.lossless?(original, format) or record.action == :copy
    %{set: set, delete: delete} = Tags.update(original, copy.tags, tag_format, lossless)

    source = Path.join(original.storage_root.path, original.relative_path)
    path = Path.join(copy.storage_root.path, copy.relative_path)
    pictures = pictures(record, source, path, copy, format)

    fields =
      for {key, values} <- set, into: %{} do
        {key, {shown(copy.tags, key), Enum.join(List.wrap(values), "; ")}}
      end
      |> Map.merge(for key <- delete, into: %{}, do: {key, {shown(copy.tags, key), nil}})

    if set == %{} and delete == [] and is_nil(pictures) do
      nil
    else
      instructions = %{set: set, delete: delete, notices: []}

      {fields, instructions} =
        case pictures do
          nil ->
            {fields, instructions}

          %{now: now, wanted: wanted} ->
            {Map.put(fields, :front_cover, {"earlier cover", "the original's cover"}),
             Map.merge(instructions, %{pictures: wanted, pictures_before: now})}
        end

      %{
        file: copy,
        tag_format: tag_format,
        changes: %{},
        fields: fields,
        instructions: instructions,
        raw_tags: true
      }
    end
  end

  defp shown(tags, key) do
    case Enum.find(tags || %{}, fn {k, _} -> String.downcase(k) == String.downcase(key) end) do
      {_, values} -> Enum.join(List.wrap(values), "; ")
      nil -> nil
    end
  end

  # A converted Copy embeds the original's cover at its format's size; a
  # copied one holds the original's pictures as they are.
  defp pictures(%CopyFile{action: :convert}, source, path, _copy, format) do
    with {:ok, now} <- SongOrbit.Artwork.Pictures.of(path) do
      wanted =
        case Converter.cover_sha(source, format) do
          nil ->
            []

          sha ->
            {:ok, bytes} = SongOrbit.Artwork.Store.read(sha)
            {mime, _} = SongOrbit.Artwork.Store.kind(bytes)
            [%{"type" => 3, "mime" => mime, "description" => "", "sha256" => sha}]
        end

      if Enum.map(now, & &1["sha256"]) == Enum.map(wanted, & &1["sha256"]),
        do: nil,
        else: %{now: now, wanted: wanted}
    else
      _ -> nil
    end
  end

  defp pictures(%CopyFile{action: :copy}, source, path, _copy, _format) do
    with {:ok, now} <- SongOrbit.Artwork.Pictures.of(path),
         {:ok, wanted} <- SongOrbit.Artwork.Pictures.of(source) do
      if Enum.map(now, & &1["sha256"]) == Enum.map(wanted, & &1["sha256"]),
        do: nil,
        else: %{now: now, wanted: wanted}
    else
      _ -> nil
    end
  end

  @doc """
  Converts these Copies again from their originals, with today's
  settings, each replacing its Copy in place. Returns the batch's ID.
  Copies whose original is gone are left out.
  """
  def convert_again(%Scope{} = scope, record_ids) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      settings = Conversion.settings()

      encoder =
        with({:ok, f} <- Conversion.ffmpeg(), do: Conversion.aac_encoder(f), else: (_ -> nil))

      plans =
        copies(states: [:audio, :settings, :tags, :current])
        |> Enum.filter(&(&1.record.id in record_ids))
        |> Enum.group_by(
          &{&1.record.conversion.release, &1.record.conversion.format, &1.copy.storage_root}
        )
        |> Enum.map(fn {{release, format, root}, items} ->
          %{
            release: release || %{id: nil},
            plan: %{
              root: root,
              format: format,
              encoder: if(format == "aac", do: encoder),
              settings: settings,
              files:
                Enum.map(items, fn item ->
                  %{
                    file: item.original,
                    to: item.copy.relative_path,
                    action: item.record.action,
                    replaces: true,
                    replaces_file_id: item.copy.id
                  }
                end)
            }
          }
        end)

      Conversion.create_many(scope, plans)
    end
  end
end
