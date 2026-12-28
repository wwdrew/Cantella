defmodule Cantella.Acquisition.Import.Place do
  @moduledoc false
  # Placing, tagging and finishing an Import (steps 2–4).

  import Ecto.Query

  require Logger

  alias Cantella.{Authorization, MusicBrainz, Naming, Repo, Tagging}
  alias Cantella.Accounts.{Scope, User}
  alias Cantella.Acquisition
  alias Cantella.Acquisition.{Download, Worker}
  alias Cantella.Acquisition.Import.State
  alias Cantella.Catalogue.{Artist, Release, Track}
  alias Cantella.Library
  alias Cantella.Library.{AudioFile, StorageRoot}

  @extras ~w(.log .cue .accurip .jpg .jpeg .png .gif .webp .pdf .txt .m3u .m3u8 .md5 .ffp)

  @doc """
  Copies or moves the files into the Import Storage Root and scans it.
  `:match` names them from the matched edition, `:as_is` from their own
  tags. Nothing is overwritten: if a file's path is taken, nothing is
  placed and the Download waits with the reason.
  """
  def place(%Download{} = download, mode) when mode in [:match, :as_is] do
    with {:kind, kind} when kind != :mixed <- {:kind, State.kind(download.files)},
         {:root, %StorageRoot{} = root} <- {:root, State.root(kind, download.artist_id)},
         {:ok, plan} <- plan(download, root, mode) do
      download = Repo.preload(download, :download_client, force: true)

      placed =
        Enum.map(plan.files, fn {file, dest} ->
          transfer!(download, file["path"], Path.join(root.path, dest))
          Map.put(file, "dest", dest)
        end)

      for {source, dest} <- plan.extras,
          do: transfer!(download, source, Path.join(root.path, dest))

      download =
        State.set(download,
          status: :importing,
          files: placed,
          match: if(mode == :match, do: download.match),
          problems: [],
          storage_root_id: root.id
        )

      if download.protocol != "torrent", do: State.clear(download)
      Library.queue_scan(root)
      Acquisition.broadcast()
      download
    else
      {:kind, :mixed} ->
        State.wait(
          download,
          [
            "It has both lossless and lossy files, which belong in different libraries. Import them separately."
          ],
          download.files,
          download.match
        )

      {:root, nil} ->
        name = kind_name(State.kind(download.files))

        State.wait(
          download,
          [
            "There's no #{name} library Cantella can write to. Set a Storage Root to hold #{name} audio, or Any, in Storage Roots."
          ],
          download.files,
          download.match
        )

      {:error, problem} ->
        State.wait(download, [problem], download.files, download.match)
    end
  end

  defp kind_name("lossless"), do: "Lossless"
  defp kind_name("lossy"), do: "Lossy"

  defp plan(download, root, mode) do
    {:ok, nodes} = Cantella.Naming.Pattern.parse(Naming.pattern_for(root))
    tracks = (download.match || %{})["tracks"] || []

    files =
      download.files
      |> Enum.with_index()
      |> Enum.map(fn {file, i} ->
        track = Enum.find(tracks, &(&1["file"] == i))

        vars =
          if mode == :match and track,
            do: match_vars(download.match, track, file),
            else: own_vars(file)

        {file, Naming.path(nodes, vars, Path.extname(file["path"]) |> String.downcase())}
      end)

    cond do
      mode == :match and
          Enum.any?(download.files |> Enum.with_index(), fn {_, i} ->
            not Enum.any?(tracks, &(&1["file"] == i))
          end) ->
        {:error,
         "Not every file has a track on the edition, so it can't be imported with it. Import it as it is instead."}

      error = first_error(files) ->
        {:error, error <> "."}

      true ->
        files = Enum.map(files, fn {file, {:ok, dest}} -> {file, dest} end)
        dests = Enum.map(files, &elem(&1, 1))
        extras = extras(download, files)

        cond do
          length(Enum.uniq(dests)) < length(dests) ->
            {:error, "The Naming Pattern gives two files the same name."}

          outside = Enum.find(dests, &(not inside?(root.path, &1))) ->
            {:error, "#{outside} would land outside #{root.name}, so nothing was placed."}

          source = unplain_source(files, extras) ->
            {:error,
             "#{Path.basename(source)} isn't a plain file any more (it's a link, or it's gone), so nothing was placed."}

          linked = Enum.find_value(dests, &linked_folder(root.path, &1)) ->
            {:error,
             "#{Path.relative_to(linked, root.path)} in #{root.name} is a link, so nothing was placed."}

          taken = Enum.find(dests, &File.exists?(Path.join(root.path, &1))) ->
            {:error, "#{taken} is already in #{root.name}, and nothing is ever overwritten."}

          true ->
            {:ok, %{files: files, extras: extras}}
        end
    end
  end

  # A symbolic link would be followed by a copy and carried by a move, pulling
  # in whatever it points at. The folder walk skips them, but a file can be
  # swapped for one after it was listed, so look again before placing.
  defp plain_file?(path), do: match?({:ok, %File.Stat{type: :regular}}, File.lstat(path))

  defp unplain_source(files, extras) do
    sources =
      Enum.map(files, fn {file, _dest} -> file["path"] end) ++ Enum.map(extras, &elem(&1, 0))

    Enum.find(sources, &(not plain_file?(&1)))
  end

  # The first folder on the way to `dest`, inside the root, that is a link: a
  # write through it would land wherever it points, outside the root.
  defp linked_folder(root, dest) do
    {_, found} =
      dest
      |> Path.dirname()
      |> Path.split()
      |> Enum.reduce_while({Path.expand(root), nil}, fn part, {dir, nil} ->
        dir = Path.join(dir, part)

        case File.lstat(dir) do
          {:ok, %File.Stat{type: :symlink}} -> {:halt, {dir, dir}}
          {:ok, _} -> {:cont, {dir, nil}}
          {:error, _} -> {:halt, {dir, nil}}
        end
      end)

    found
  end

  # A destination must stay inside the Storage Root, whatever the tags said.
  defp inside?(root, dest) do
    root = Path.expand(root)
    expanded = Path.expand(dest, root)
    Path.type(dest) == :relative and String.starts_with?(expanded, root <> "/")
  end

  # The download's other files, into the folder its first audio file goes
  # to, unless one of the same name is there.
  defp extras(download, [{_file, first} | _]) do
    folder = Path.dirname(first)

    download.local_path
    |> State.all_paths()
    |> Enum.filter(&(String.downcase(Path.extname(&1)) in @extras))
    |> Enum.uniq_by(&Path.basename/1)
    |> Enum.map(&{&1, Path.join(folder, Path.basename(&1))})
  end

  # Picard's variables for a file on the matched edition, as `Naming`
  # gives them for a catalogued one, from a Release built only in memory.
  defp match_vars(match, track, file) do
    values = match["values"]
    album_artist = %Artist{name: values["album_artist"]}

    tracks =
      for t <- match["tracks"] do
        %Track{
          title: t["title"],
          disc_number: t["disc"],
          track_number: t["number"],
          artist: %Artist{name: t["artist"]},
          artist_id: t["artist"]
        }
      end

    release = %Release{
      title: values["album"],
      date: values["date"],
      compilation: values["compilation"] == true,
      musicbrainz_id: values["release_mbid"],
      artist: album_artist,
      tracks: tracks
    }

    this =
      Enum.find(tracks, &(&1.disc_number == track["disc"] and &1.track_number == track["number"]))

    vars(release, this, file, values)
  end

  defp own_vars(file) do
    tags = file["tags"]
    album_artist = %Artist{name: tags["album_artist"] || tags["artist"] || "Unknown artist"}

    track = %Track{
      title: tags["title"] || Path.basename(file["path"], Path.extname(file["path"])),
      disc_number: tags["disc"] || 1,
      track_number: tags["track"],
      artist: %Artist{name: tags["artist"] || album_artist.name}
    }

    release = %Release{
      title: tags["album"] || "Unknown album",
      date: tags["date"],
      artist: album_artist,
      tracks: [track]
    }

    vars(release, track, file, tags)
  end

  # Why the first file that can't be named can't, or nil.
  defp first_error(files) do
    Enum.find_value(files, fn
      {_file, {:error, why}} -> why
      _ -> nil
    end)
  end

  defp vars(release, track, file, values) do
    audio_file = %AudioFile{
      relative_path: Path.basename(file["path"]),
      format: AudioFile.format_for(file["path"]),
      bitrate: file["bitrate"],
      bit_depth: file["bit_depth"],
      sample_rate: file["sample_rate"],
      duration_ms: file["duration_ms"],
      tags: %{}
    }

    release
    |> Naming.variables(track, audio_file)
    |> Map.merge(%{
      "originaldate" => values["original_date"],
      "originalyear" => values["original_date"] && String.slice(values["original_date"], 0, 4),
      "genre" => values["genre"]
    })
  end

  # Torrents are copied, so they keep seeding; Usenet and Soulseek
  # downloads, with nothing to seed, are moved.
  # Written under a hidden name first, so a Scan never reads half a file.
  defp transfer!(download, source, dest) do
    # `plan` checked this, but a link could have replaced the file since.
    unless plain_file?(source), do: raise("#{source} is no longer a plain file")

    File.mkdir_p!(Path.dirname(dest))

    partial =
      Path.join(Path.dirname(dest), ".cantella-import-#{download.id}-#{Path.basename(dest)}")

    if download.protocol != "torrent" and File.rename(source, partial) == :ok do
      :ok
    else
      File.cp!(source, partial)
      if download.protocol != "torrent", do: File.rm(source)
    end

    File.rename!(partial, dest)
  end

  ## 3. Tagging, once scanned

  @doc """
  Moves on every Import whose files Cantella has now catalogued: writes
  the edition's values as a Tag Change, then queues finishing it.
  """
  def continue do
    for download <-
          Repo.all(from d in Download, where: d.status == :importing and is_nil(d.tag_change_id)) do
      continue(download)
    end

    :ok
  end

  defp continue(download) do
    dests = Enum.map(download.files, & &1["dest"])

    files =
      Repo.all(
        from f in AudioFile,
          where:
            f.storage_root_id == ^download.storage_root_id and f.relative_path in ^dests and
              is_nil(f.missing_since) and not is_nil(f.track_id)
      )

    cond do
      length(files) < length(dests) ->
        :waiting

      is_nil(download.match) ->
        State.set(download, release_id: release_of(files))
        queue_finish(download)

      true ->
        case scope(download) do
          {:ok, scope} -> tag(download, files, scope)
          {:error, problem} -> State.wait(download, [problem], download.files, download.match)
        end
    end
  end

  defp tag(download, files, scope) do
    by_dest = Map.new(files, &{&1.relative_path, &1})
    match = download.match
    values = match["values"]

    entries =
      for {file, i} <- Enum.with_index(download.files),
          audio_file = by_dest[file["dest"]],
          track = Enum.find(match["tracks"], &(&1["file"] == i)),
          entry =
            entry(
              audio_file,
              MusicBrainz.tagging_edits(values, track, acoustid_id: file["acoustid_id"])
            ),
          do: entry

    title = values["album"] || match["title"]

    plan =
      entries
      |> Tagging.split_writable()
      |> Map.put(:discard, [])

    {:ok, change} =
      Tagging.record_change(scope, plan,
        kind: :import,
        summary: "#{title}: tagged as imported from MusicBrainz",
        release_id: release_of(files),
        label: title,
        details: %{"download_id" => download.id, "release_mbid" => match["release_id"]}
      )

    download = State.set(download, tag_change_id: change.id, release_id: release_of(files))
    queue_finish(download)
  end

  defp entry(audio_file, wanted) do
    current = Tagging.file_values(audio_file)

    changed =
      for {field, value} <- wanted,
          not Tagging.same_value?(value, current[field]),
          into: %{},
          do: {field, value}

    if changed != %{}, do: Tagging.build_entry(audio_file, current, changed)
  end

  defp release_of(files) do
    files
    |> Enum.map(& &1.track_id)
    |> then(&Repo.all(from t in Track, where: t.id in ^&1, select: t.release_id))
    |> Enum.frequencies()
    |> Enum.max_by(&elem(&1, 1), fn -> {nil, 0} end)
    |> elem(0)
  end

  # Who the import's writes are made as: whoever decided it, else whoever
  # grabbed it.
  defp scope(download) do
    download = Repo.preload(download, [:decided_by, :grabbed_by], force: true)

    case download.decided_by || download.grabbed_by do
      %User{} = user ->
        scope = Scope.for_user(user)

        if Authorization.can?(scope, :edit_library),
          do: {:ok, scope},
          else:
            {:error, "#{user.username} can no longer change the library, so it can't be tagged."}

      nil ->
        {:error, "Whoever grabbed it is no longer a User, so it can't be tagged."}
    end
  end

  defp queue_finish(download),
    do: Oban.insert(Worker.new(%{"task" => "finish_import", "download_id" => download.id}))

  ## 4. Finishing

  @doc """
  Once the import's Tag Change is written: links the Release to its
  MusicBrainz release, fixes its cover and writes its ReplayGain, each
  as its usual change, then marks the Download imported. `{:snooze, s}`
  while the Tag Change is still being written.
  """
  def finish(%Download{status: :importing} = download) do
    change =
      download.tag_change_id && Repo.get(Cantella.Tagging.TagChange, download.tag_change_id)

    if change && change.status != :completed do
      {:snooze, 15}
    else
      release_id = current_release(download) || download.release_id

      with id when is_binary(id) <- release_id,
           {:ok, scope} <- scope(download) do
        if download.match,
          do: MusicBrainz.perform(%{"task" => "link_release", "release_id" => id})

        if download.uncatalogued_kind,
          do:
            Cantella.Catalogue.Uncatalogued.mark(
              scope,
              id,
              download.uncatalogued_kind,
              "Downloaded: #{download.title}"
            )

        cover(scope, id)
        replaygain(scope, id)
      end

      download =
        State.set(download,
          status: :imported,
          imported_at: DateTime.utc_now(),
          release_id: release_id
        )

      Cantella.Acquisition.Upgrades.after_import(download)
      Acquisition.broadcast()
      :ok
    end
  end

  def finish(_download), do: :ok

  # The Release the imported files are on now, after tagging.
  defp current_release(download) do
    dests = Enum.map(download.files, & &1["dest"])

    from(f in AudioFile,
      where: f.storage_root_id == ^download.storage_root_id and f.relative_path in ^dests
    )
    |> Repo.all()
    |> release_of()
  end

  defp cover(scope, release_id) do
    Cantella.Artwork.check(release_id)
    Cantella.Artwork.Sources.refresh(release_id)
    Cantella.Artwork.Fix.start(scope, release_id)
  rescue
    exception -> best_effort_failed("cover", release_id, exception, __STACKTRACE__)
  end

  defp replaygain(scope, release_id) do
    if Cantella.ReplayGain.enabled?() do
      Cantella.ReplayGain.measure(release_id)
      Cantella.ReplayGain.write(scope, [release_id])
    end
  rescue
    exception -> best_effort_failed("ReplayGain", release_id, exception, __STACKTRACE__)
  end

  # Cover and ReplayGain never undo an Import, but a failure is logged.
  defp best_effort_failed(step, release_id, exception, stacktrace) do
    Logger.warning(
      "Import #{step} for Release #{release_id} failed: " <>
        Exception.format(:error, exception, stacktrace)
    )

    :error
  end
end
