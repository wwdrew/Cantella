defmodule Cantella.Artwork do
  @moduledoc """
  The Artwork finder (#64): what each Release's front cover looks like, in
  its folder images and embedded in its files, and what's wrong with it.

  Art is judged per folder (decision 12). The problems:

    * `no_artwork` - no folder image and nothing embedded
    * `folder_only` - a folder image, but no file embeds a cover
    * `embedded_only` - files embed a cover, but there's no folder image
    * `missing_from_some` - some tracks carry no cover while others do,
      or a disc's folder has none while another's does
    * `disagrees` - the folder images and embedded covers show different
      pictures, judged by look (decision 3)
    * `not_front` - an embedded picture isn't marked as the front cover
      (decision 10)

  And two warnings: Small, when the largest copy of the cover is under the
  `artwork_min_size` setting on its short side (decision 5), and
  Different from the edition, when it shows another picture than the
  linked edition's front cover (decision 6). Warnings never count towards
  Needs attention.

  Keep mine on a Release silences all of it until the art changes. Nothing
  here writes to a Storage Root.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo, Settings}
  alias Cantella.Accounts.Scope
  alias Cantella.Artwork.{Check, Image, Sources, Worker}
  alias Cantella.Catalogue.{Release, Track}
  alias Cantella.Library.AudioFile
  alias Cantella.Media.Mutagen

  @topic "artwork"

  # The folder image names Cantella reads, as Kodi, Jellyfin and Plex do
  # (decision 8).
  @folder_names ~w(cover folder front album artwork)
  @extensions ~w(.jpg .jpeg .png)

  @problems ~w(no_artwork folder_only embedded_only missing_from_some disagrees not_front)
  @default_min_size 1000

  def problems, do: @problems

  def subscribe, do: Cantella.Events.subscribe(@topic)
  def broadcast, do: Cantella.Events.broadcast(@topic, {:artwork, :changed})

  ## Settings

  @doc "The short side, in pixels, under which a cover is Small."
  def min_size, do: Settings.get("artwork_min_size", @default_min_size)

  @doc "Sets the Small threshold. Admins only."
  def set_min_size(%Scope{} = scope, size) do
    with true <- Authorization.can?(scope, :manage_settings) || {:error, :unauthorized},
         {px, ""} when px in 100..10_000 <- Integer.parse(to_string(size)) do
      Settings.put("artwork_min_size", px)
      broadcast()
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid}
    end
  end

  # How big an embedded cover may be, by audio format: a cover is a bigger
  # share of a lossy file (decision 4).
  @embed_sizes %{
    "flac" => 1000,
    "alac" => 1000,
    "mp3" => 600,
    "aac" => 600,
    "vorbis" => 600,
    "opus" => 600
  }

  @doc "The embedded cover size for each audio format: `%{codec => px}`."
  def embed_sizes, do: Map.merge(@embed_sizes, Settings.get("artwork_embed_sizes", %{}))

  @doc "The embedded cover size for files of `codec`."
  def embed_size(codec), do: Map.get(embed_sizes(), codec, 600)

  @doc "Sets the embedded cover sizes (`%{codec => px}`). Admins only."
  def set_embed_sizes(%Scope{} = scope, sizes) do
    with true <- Authorization.can?(scope, :manage_settings) || {:error, :unauthorized},
         parsed when is_map(parsed) <- parse_sizes(sizes) do
      Settings.put("artwork_embed_sizes", parsed)
      broadcast()
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid}
    end
  end

  defp parse_sizes(sizes) do
    Enum.reduce_while(sizes, %{}, fn {codec, size}, acc ->
      case Integer.parse(to_string(size)) do
        {px, ""} when px in 100..10_000 and is_map_key(@embed_sizes, codec) ->
          {:cont, Map.put(acc, codec, px)}

        _ ->
          {:halt, :invalid}
      end
    end)
  end

  # The Cover Art Archive's image types (Picard uses the same names).
  @image_types ~w(Front Back Booklet Medium Tray Obi Spine Liner Sticker Poster)

  def image_types_offered, do: @image_types

  @doc "The image types to fetch for a Release's folder: Front only unless an Admin asks for more."
  def image_types, do: Settings.get("artwork_image_types", ["Front"])

  @doc "Sets the image types (Front is always one). Admins only."
  def set_image_types(%Scope{} = scope, types) do
    with true <- Authorization.can?(scope, :manage_settings) || {:error, :unauthorized} do
      Settings.put("artwork_image_types", [
        "Front" | Enum.filter(types, &(&1 in @image_types and &1 != "Front"))
      ])

      queue_check(Repo.all(from c in Check, select: c.release_id))
      broadcast()
    end
  end

  ## Checking

  @doc "At startup: checks every Release not yet checked."
  def start do
    if migrated?(), do: queue_sweep()
    :ok
  end

  defp migrated? do
    Ecto.Migrator.migrations(Repo) |> Enum.all?(fn {status, _, _} -> status == :up end)
  end

  @doc "Queues looking for Releases never checked, or whose folder images changed."
  def queue_sweep, do: Oban.insert(Worker.new(%{"task" => "sweep"}))

  @doc "Marks these Releases' art to be checked again, and queues the check."
  def queue_check([]), do: :ok

  def queue_check(release_ids) do
    now = DateTime.utc_now(:second)

    Repo.insert_all(
      Check,
      for(id <- Enum.uniq(release_ids), do: %{release_id: id, inserted_at: now, updated_at: now}),
      on_conflict: [set: [stale: true, updated_at: now]],
      conflict_target: :release_id
    )

    {:ok, _} = Oban.insert(Worker.new(%{"task" => "check"}))
    :ok
  end

  @doc false
  def perform(%{"task" => "check"}) do
    Repo.all(from c in Check, where: c.stale, select: c.release_id)
    |> Enum.each(&check/1)
  end

  def perform(%{"task" => "sweep"}), do: sweep()

  # The edition's covers, then the Release checked again against them.
  def perform(%{"task" => "sources", "release_id" => release_id}) do
    with :ok <- Sources.refresh(release_id) do
      queue_check([release_id])
    end
  end

  def perform(%{"task" => "sources_due"}) do
    Repo.all(from c in Check, where: not c.stale, select: c.release_id)
    |> Enum.each(&queue_sources/1)
  end

  @doc "Queues fetching the edition covers of Releases newly linked, or linked differently."
  def queue_sources_due do
    if Cantella.MusicBrainz.configured?() or Cantella.Discogs.configured?(),
      do: Oban.insert(Worker.new(%{"task" => "sources_due"}))

    :ok
  end

  defp queue_sources(release_id) do
    if Sources.due?(release_id) do
      Oban.insert(
        Worker.new(%{"task" => "sources", "release_id" => release_id},
          meta: %{label: "Artwork · edition covers"}
        )
      )
    end
  end

  # Releases never checked, and those whose folder images changed since
  # (a cover added or replaced by another tool), are checked again.
  defp sweep do
    unchecked =
      Repo.all(
        from r in Release,
          left_join: c in Check,
          on: c.release_id == r.id,
          where: is_nil(c.release_id),
          select: r.id
      )

    changed =
      Repo.all(from c in Check, where: not c.stale)
      |> Enum.filter(&(listing(Enum.map(&1.folders, fn f -> f["path"] end)) != &1.listing))
      |> Enum.map(& &1.release_id)

    if changed != [] do
      # The cover shown for the Release may have changed too.
      Repo.update_all(from(r in Release, where: r.id in ^changed), set: [artwork_checked_at: nil])
      Cantella.Catalogue.Artwork.refresh_pending()
    end

    queue_check(unchecked ++ changed)
  end

  @doc "An Editor checks one Release's art now."
  @spec check(Scope.t(), Ecto.UUID.t()) :: :ok | {:error, :unauthorized}
  def check(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      check(release_id)
      :ok
    end
  end

  @doc "Checks one Release's art now. For jobs and imports, which have no one asking."
  def check(release_id) do
    seen = Repo.get(Check, release_id)

    case files(release_id) do
      [] ->
        if seen, do: Repo.delete(seen)

      files ->
        folders =
          files
          |> Enum.group_by(fn {path, _pictures} -> Path.dirname(path) end)
          |> Enum.sort_by(&elem(&1, 0))
          |> Enum.map(&folder/1)

        images = images(folders)
        edition = List.first(Sources.covers(release_id))
        album_cover = List.first(Sources.covers(release_id, album: true))
        edition_image = edition && Repo.get(Image, edition["sha256"])

        changes = [
          folders: Enum.map(folders, &Map.delete(&1, :measured)),
          problems: problems_of(folders),
          largest:
            images |> Enum.map(&min(&1.width || 0, &1.height || 0)) |> Enum.max(fn -> nil end),
          signature: signature(folders),
          edition: edition,
          album_cover: album_cover,
          extras: extras(release_id, folders),
          edition_linked: Sources.links(release_id) != [],
          # Your art shows another picture than the edition's (a warning).
          edition_differs:
            edition_image != nil and images != [] and
              not Enum.any?(images, &Image.same_picture?(&1, edition_image)),
          listing: listing(Enum.map(folders, & &1["path"])),
          stale: false,
          checked_at: DateTime.utc_now(:second),
          updated_at: DateTime.utc_now(:second)
        ]

        # Marked stale again while this ran: leave it for the next check.
        query =
          if seen,
            do:
              from(c in Check,
                where: c.release_id == ^release_id and c.updated_at == ^seen.updated_at
              ),
            else: from(c in Check, where: c.release_id == ^release_id)

        if seen do
          Repo.update_all(query, set: changes)
        else
          Repo.insert!(
            struct(Check, [release_id: release_id, inserted_at: changes[:checked_at]] ++ changes),
            on_conflict: :nothing,
            conflict_target: :release_id
          )
        end
    end

    queue_sources(release_id)
    broadcast()
    :ok
  end

  # The edition's other images of the types asked for that the Release's
  # folder doesn't have yet, each named as Picard names an image with its
  # "Primary image type as the file name" option: its first type, with
  # " (1)", " (2)"… for repeats: "back.jpg", "booklet.jpg", "booklet (1).jpg".
  defp extras(release_id, [first | _]) do
    wanted = image_types() -- ["Front"]
    present = first["path"] |> File.ls() |> elem_or([]) |> MapSet.new(&String.downcase/1)

    Sources.extras(release_id)
    |> Enum.filter(fn extra -> Enum.any?(extra["types"], &(&1 in wanted)) end)
    |> Enum.map_reduce(%{}, fn extra, seen ->
      # Picard's "primary image type as the file name": the first type.
      type = extra["types"] |> List.first() |> String.downcase()
      n = Map.get(seen, type, 0)
      stem = if n == 0, do: type, else: "#{type} (#{n})"

      ext =
        extra["url"] |> URI.parse() |> Map.get(:path, "") |> Path.extname() |> String.downcase()

      name = stem <> if(ext in [".jpg", ".jpeg", ".png", ".gif"], do: ext, else: ".jpg")
      {Map.merge(extra, %{"name" => name}), Map.put(seen, type, n + 1)}
    end)
    |> elem(0)
    |> Enum.reject(&MapSet.member?(present, String.downcase(&1["name"])))
  end

  defp extras(_release_id, []), do: []

  defp elem_or({:ok, value}, _default), do: value
  defp elem_or(_error, default), do: default

  # The Release's present files: {absolute path, embedded picture summaries}.
  defp files(release_id) do
    Repo.all(
      from f in AudioFile,
        join: t in Track,
        on: f.track_id == t.id,
        join: r in assoc(f, :storage_root),
        where: t.release_id == ^release_id and is_nil(f.missing_since),
        order_by: [t.disc_number, t.track_number, f.relative_path],
        select: {fragment("? || '/' || ?", r.path, f.relative_path), f.pictures}
    )
  end

  defp folder({dir, files}) do
    folder_images =
      for name <- candidates(dir),
          {:ok, bytes} <- [File.read(Path.join(dir, name))] do
        {name, measured(bytes)}
      end

    embedded =
      for {path, pictures} <- files, pictures not in [nil, []] do
        image =
          case Mutagen.front_cover(path) do
            {:ok, %{data: bytes}} -> measured(bytes)
            _ -> nil
          end

        {image, Enum.any?(pictures, &(&1["type"] == "Front cover"))}
      end

    %{
      "dir" => Path.basename(dir),
      "path" => dir,
      "tracks" => length(files),
      "images" =>
        for {name, image} <- folder_images do
          image |> summary() |> Map.put("name", name)
        end,
      "embedded" =>
        for {image, marks} <- Enum.group_by(embedded, &elem(&1, 0), &elem(&1, 1)),
            image != nil do
          image
          |> summary()
          |> Map.merge(%{"count" => length(marks), "unmarked" => Enum.count(marks, &(!&1))})
        end,
      "bare" => length(files) - length(embedded),
      measured:
        Enum.map(folder_images, &elem(&1, 1)) ++
          Enum.reject(Enum.map(embedded, &elem(&1, 0)), &is_nil/1)
    }
  end

  # Measured, with a thumbnail stored to show it by.
  defp measured(bytes) do
    Cantella.Catalogue.Artwork.store(bytes)
    Image.measure(bytes)
  end

  defp summary(%Image{} = image),
    do: %{"sha256" => image.sha256, "width" => image.width, "height" => image.height}

  defp images(folders), do: Enum.flat_map(folders, & &1.measured)

  @doc "The folder images in `dir` Cantella reads, in priority order, in any letter case."
  def candidates(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.filter(fn name ->
          String.downcase(Path.extname(name)) in @extensions and
            String.downcase(Path.rootname(name)) in @folder_names
        end)
        |> Enum.sort_by(fn name ->
          {Enum.find_index(@folder_names, &(&1 == String.downcase(Path.rootname(name)))), name}
        end)

      _ ->
        []
    end
  end

  @doc "Other images in `dir`: any picture file that isn't a folder cover name."
  def other_images(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        covers = candidates(dir)

        names
        |> Enum.filter(&(String.downcase(Path.extname(&1)) in @extensions and &1 not in covers))
        |> Enum.sort()

      _ ->
        []
    end
  end

  defp problems_of(folders) do
    per_folder = Enum.map(folders, &folder_problems/1)

    found =
      if Enum.all?(per_folder, &(:none in &1)),
        do: ["no_artwork"],
        else:
          Enum.flat_map(per_folder, fn p ->
            Enum.map(p, &if(&1 == :none, do: "missing_from_some", else: &1))
          end)

    Enum.filter(@problems, &(&1 in found))
  end

  defp folder_problems(folder) do
    has_image = folder["images"] != []
    embedded = folder["embedded"] |> Enum.map(& &1["count"]) |> Enum.sum()

    [
      {not has_image and embedded == 0 and folder["bare"] == folder["tracks"], :none},
      {has_image and embedded == 0, "folder_only"},
      {not has_image and embedded > 0, "embedded_only"},
      {embedded > 0 and folder["bare"] > 0, "missing_from_some"},
      {length(Image.pictures(folder.measured)) > 1, "disagrees"},
      {Enum.any?(folder["embedded"], &(&1["unmarked"] > 0)), "not_front"}
    ]
    |> Enum.filter(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end

  defp signature(folders) do
    folders
    |> Enum.map(fn f ->
      {f["path"], Enum.map(f["images"], &{&1["name"], &1["sha256"]}),
       Enum.map(f["embedded"], &{&1["sha256"], &1["count"], &1["unmarked"]}) |> Enum.sort(),
       f["bare"]}
    end)
    |> :erlang.term_to_binary()
    |> Image.sha256()
  end

  # What the folder images are, cheaply: their names, sizes and times.
  defp listing(dirs) do
    dirs
    |> Enum.sort()
    |> Enum.map(fn dir ->
      stats =
        for name <- candidates(dir),
            {:ok, %File.Stat{size: size, mtime: mtime}} <- [File.stat(Path.join(dir, name))],
            do: {name, size, mtime}

      {dir, stats}
    end)
    |> :erlang.term_to_binary()
    |> Image.sha256()
  end

  ## Reading

  @doc """
  Releases whose art needs a look, problems first: `[%{release, check,
  problems, warnings}]`. `rule` narrows it to one problem, `"small"`, or
  `"kept"` for those silenced with Keep mine.
  """
  def list(rule \\ nil) do
    min = min_size()

    from(c in Check,
      join: r in Release,
      on: r.id == c.release_id,
      left_join: a in assoc(r, :artist),
      where: not is_nil(c.checked_at),
      order_by: [desc: fragment("cardinality(?) > 0", c.problems), asc: a.name, asc: r.title],
      preload: [release: {r, artist: a}]
    )
    |> filter(rule, min)
    |> Repo.all()
    |> Enum.map(&row(&1, min))
  end

  defp filter(query, "kept", _min),
    do: where(query, [c], c.kept_signature == c.signature)

  defp filter(query, rule, min) do
    query = where(query, [c], is_nil(c.kept_signature) or c.kept_signature != c.signature)

    case rule do
      "small" ->
        where(query, [c], c.largest < ^min)

      "different_from_edition" ->
        where(query, [c], c.edition_differs)

      rule when rule in @problems ->
        where(query, [c], ^rule in c.problems)

      _ ->
        where(
          query,
          [c],
          fragment("cardinality(?) > 0", c.problems) or c.largest < ^min or c.edition_differs
        )
    end
  end

  defp row(%Check{} = check, min) do
    %{
      release: check.release,
      check: check,
      problems: check.problems,
      warnings: warnings(check, min),
      kept: kept?(check)
    }
  end

  defp warnings(%Check{} = check, min) do
    [
      {is_integer(check.largest) and check.largest < min, "small"},
      {check.edition_differs, "different_from_edition"}
    ]
    |> Enum.filter(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end

  defp kept?(%Check{kept_signature: nil}), do: false
  defp kept?(%Check{kept_signature: kept, signature: signature}), do: kept == signature

  @doc "A Release's checked art, as `list/1` rows it, or nil before it's checked."
  def for_release(release_id) do
    case Repo.get(Check, release_id) do
      %Check{checked_at: %DateTime{}} = check ->
        check |> Repo.preload(release: :artist) |> row(min_size())

      _ ->
        nil
    end
  end

  @doc "How many Releases have problems, for each rule and warning: `%{rule => count}`."
  def counts do
    rows = list()

    (@problems ++ ["small", "different_from_edition"])
    |> Map.new(fn rule ->
      {rule, Enum.count(rows, &(rule in &1.problems or rule in &1.warnings))}
    end)
    |> Map.put("kept", Repo.aggregate(filter(from(c in Check), "kept", 0), :count))
  end

  @doc "For Editors: Releases with art problems (not warnings, not kept)."
  def attention(%Scope{} = scope) do
    if Authorization.can?(scope, :edit_library) do
      rows = Enum.filter(list(), &(&1.problems != []))
      %{count: length(rows), examples: Enum.take(rows, 3)}
    else
      %{count: 0, examples: []}
    end
  end

  ## Keep mine

  @doc "Keeps a Release's art as it is: silences its problems and warnings until it changes."
  def keep(%Scope{} = scope, release_id) do
    with true <- Authorization.can?(scope, :edit_library) || {:error, :unauthorized},
         %Check{signature: signature} when is_binary(signature) <- Repo.get(Check, release_id) do
      Repo.update_all(from(c in Check, where: c.release_id == ^release_id),
        set: [
          kept_signature: signature,
          kept_by_id: scope.user.id,
          kept_at: DateTime.utc_now(:second)
        ]
      )

      broadcast()
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  @doc "Undoes Keep mine."
  def unkeep(%Scope{} = scope, release_id) do
    with true <- Authorization.can?(scope, :edit_library) || {:error, :unauthorized} do
      Repo.update_all(from(c in Check, where: c.release_id == ^release_id),
        set: [kept_signature: nil, kept_by_id: nil, kept_at: nil]
      )

      broadcast()
    end
  end
end
