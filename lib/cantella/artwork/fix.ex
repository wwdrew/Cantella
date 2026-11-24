defmodule Cantella.Artwork.Fix do
  @moduledoc """
  Fixing a Release's front cover from the images it already has (#64,
  decisions 2, 3, 4, 8 and 10), as an Artwork Change: planned for a
  preview, then recorded and written like any Tag Change.

  The cover used is the Release's own picture: when every image shows the
  same one, its largest copy; when they disagree, the one the Editor
  picks. Then, folder by folder:

    * a folder with no folder image gets `cover.<ext>`, the image exactly
      as it is; a picked cover replaces a `cover.*` file showing another
      picture, keeping its name and letter case
    * a file with no pictures gets the cover embedded, shrunk to its
      format's size
    * a file whose cover is the same picture but not marked as front is
      re-marked, same bytes
    * a file whose cover is another picture gets the picked one instead

  Other pictures and other folder images are never touched.
  """

  import Ecto.Query

  alias Cantella.{Artwork, Authorization, Repo, Tagging}
  alias Cantella.Accounts.Scope
  alias Cantella.Artwork.{Check, Image, Pictures, Sources, Store}
  alias Cantella.Catalogue.{Release, Track}
  alias Cantella.Library.AudioFile

  @doc """
  The pictures a Release's images and its edition's covers show, to pick
  from: `[%{sha256, own, members, width, height, where}]`: each picture's
  largest copy, the largest of the Release's own copies (nil when only the
  edition has it), every copy's SHA-256, and where they are. The Release's
  own pictures come first, then the edition's (the Cover Art Archive's
  first).
  """
  def choices(release_id) do
    case Repo.get(Check, release_id) do
      %Check{folders: folders} ->
        own =
          for folder <- folders,
              {image, where} <-
                Enum.map(folder["images"], &{&1, &1["name"]}) ++
                  Enum.map(folder["embedded"], &{&1, "embedded in #{&1["count"]}"}) do
            {Repo.get(Image, image["sha256"]), where}
          end
          |> Enum.reject(&is_nil(elem(&1, 0)))

        # Every other image in its folders is a candidate too (back, booklet,
        # a differently named cover): the picker offers all of them.
        own = own ++ other_images(release_id)

        in_folder =
          for folder <- folders, image <- folder["images"], reduce: %{} do
            acc -> Map.update(acc, image["sha256"], [image["name"]], &(&1 ++ [image["name"]]))
          end

        in_folder =
          Enum.reduce(other_images(release_id), in_folder, fn {image, name}, acc ->
            Map.update(acc, image.sha256, [name], &(&1 ++ [name]))
          end)

        embedded =
          for folder <- folders, e <- folder["embedded"], reduce: %{} do
            acc -> Map.update(acc, e["sha256"], e["count"], &(&1 + e["count"]))
          end

        edition = located(Sources.covers(release_id))
        album = located(Sources.covers(release_id, album: true))
        searched_covers = Sources.covers(release_id, search: true)
        searched = located(searched_covers)
        own_shas = MapSet.new(own, &elem(&1, 0).sha256)
        edition_shas = MapSet.new(edition, &elem(&1, 0).sha256)
        # Searched covers are offered, never chosen for you: like the album's.
        album_shas = MapSet.new(album ++ searched, &elem(&1, 0).sha256)
        located = own ++ edition ++ album ++ searched

        # How specific each copy is to this Release (Artwork.Search tiers);
        # its own pictures and its linked edition's are this edition's.
        tiers =
          Map.new(album, &{elem(&1, 0).sha256, "album"})
          |> Map.merge(Map.new(searched_covers, &{&1["sha256"], &1["tier"] || "album"}))
          |> Map.merge(Map.new(own ++ edition, &{elem(&1, 0).sha256, "edition"}))

        # The Release's own pictures and its edition's are grouped by what
        # they show; a picture found elsewhere (the album's, a store's)
        # joins one only when it isn't the Release's own, so a `cover.jpg`
        # made for this Release is always offered as itself (#169), never
        # folded into a larger lookalike that would replace it.
        {specific, foreign} =
          Enum.split_with(located, fn {image, _} ->
            image.sha256 in own_shas or image.sha256 in edition_shas
          end)

        specific
        |> Enum.map(&elem(&1, 0))
        |> Image.pictures()
        |> then(fn groups ->
          foreign
          |> Enum.map(&elem(&1, 0))
          |> Enum.uniq_by(& &1.sha256)
          |> Enum.reject(&Enum.any?(groups, fn g -> &1 in g end))
          |> Enum.reduce(groups, &join_foreign(&1, &2, own_shas))
        end)
        |> Enum.map(fn group ->
          best = Enum.max_by(group, &area/1)
          shas = MapSet.new(group, & &1.sha256)
          mine = Enum.filter(group, &MapSet.member?(own_shas, &1.sha256))

          %{
            sha256: best.sha256,
            own: if(mine != [], do: Enum.max_by(mine, &area/1).sha256),
            # Only the album's usual cover shows it: never chosen for you.
            album: Enum.all?(group, &MapSet.member?(album_shas, &1.sha256)),
            members: Enum.map(group, & &1.sha256),
            # Where the Release has it now: folder file names, and how many
            # files embed it.
            folder: Enum.flat_map(shas, &Map.get(in_folder, &1, [])) |> Enum.uniq(),
            embedded: shas |> Enum.map(&Map.get(embedded, &1, 0)) |> Enum.sum(),
            tier: group |> Enum.map(&tiers[&1.sha256]) |> Enum.min_by(&tier_rank/1),
            width: best.width,
            height: best.height,
            where: for({image, where} <- located, image.sha256 in shas, uniq: true, do: where)
          }
        end)
        |> Enum.sort_by(&{is_nil(&1.own), &1.album})

      nil ->
        []
    end
  end

  # A found picture joins a group showing the same one, unless that group
  # holds one of the Release's own; else it stands alone.
  defp join_foreign(image, groups, own_shas) do
    idx =
      Enum.find_index(groups, fn [first | _] = group ->
        Image.same_picture?(first, image) and
          not Enum.any?(group, &MapSet.member?(own_shas, &1.sha256))
      end)

    if idx,
      do: List.update_at(groups, idx, &(&1 ++ [image])),
      else: groups ++ [[image]]
  end

  defp located(covers) do
    for cover <- covers,
        image = Repo.get(Image, cover["sha256"]),
        image != nil,
        do: {image, cover["label"] || Sources.name(cover["source"])}
  end

  defp tier_rank("edition"), do: 0
  defp tier_rank("album"), do: 1
  defp tier_rank(_store), do: 2

  @doc """
  The best of the choices, as an Editor would pick: a picture specific to
  this Release first (its own, its edition's, or a found edition's),
  then the album's, then the stores'; the largest within each; anything
  under the minimum size after all the rest. Nil when there are none.
  """
  def best([]), do: nil

  def best(choices) do
    min = Artwork.min_size()

    choices
    |> Enum.min_by(fn c ->
      {min(c.width || 0, c.height || 0) < min, tier_rank(c.tier),
       -((c.width || 0) * (c.height || 0))}
    end)
  end

  # The images in the Release's folders that aren't a recognised folder
  # cover: `[{image, name}]`, measured and kept so they can be shown.
  defp other_images(release_id) do
    for dir <- release_id |> files() |> Enum.map(&Path.dirname(path(&1))) |> Enum.uniq(),
        name <- Artwork.other_images(dir),
        {:ok, bytes} <- [File.read(Path.join(dir, name))],
        image = Image.measure(bytes),
        image.width != nil do
      Store.put(bytes)
      {image, name}
    end
  end

  defp area(image), do: (image.width || 0) * (image.height || 0)

  @doc """
  Plans fixing a Release's cover. With `pick` (any copy's SHA-256), that
  picture's largest copy is the cover, an edition's included, so a smaller
  copy of it is upgraded. Without, the cover is the Release's one picture
  as it has it, or the edition's when it has none. A Tagging plan plus
  `folder` steps, `choices`, and `needs_pick` when there's no one answer.
  """
  def plan(%Scope{} = scope, release_id, pick \\ nil) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Release{} = release <- Repo.get(Release, release_id) || {:error, :not_found} do
      choices = choices(release_id)
      own = Enum.filter(choices, & &1.own)

      source =
        cond do
          pick -> choices |> Enum.find(&(pick in &1.members)) |> then(&(&1 && &1.sha256))
          length(own) == 1 -> hd(own).own
          own == [] and choices != [] and not hd(choices).album -> hd(choices).sha256
          true -> nil
        end

      base = %{
        release: release,
        choices: choices,
        pick: source,
        needs_pick: source == nil and choices != [],
        files: [],
        unwritable: [],
        unchanged: 0,
        notices: [],
        folder: []
      }

      cond do
        choices == [] -> {:error, :no_artwork}
        source == nil -> {:ok, base}
        true -> {:ok, planned(base, release, source, pick != nil)}
      end
    end
  end

  @doc """
  Plans fixing a Release's cover with the folder and the files chosen
  apart (#169): `picks` is `%{embed: sha | nil, folder: sha | nil}`, each
  any copy's SHA-256 of a picture from `choices/1`; nil leaves that side
  as it is. Like `plan/3` otherwise, and just as reversible: whatever a
  folder step replaces is kept, and every file's Tag Snapshot is taken
  before it's written.
  """
  def plan_picks(%Scope{} = scope, release_id, %{} = picks) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Release{} = release <- Repo.get(Release, release_id) || {:error, :not_found} do
      choices = choices(release_id)

      resolve = fn sha ->
        sha && choices |> Enum.find(&(sha in &1.members)) |> then(&(&1 && &1.sha256))
      end

      embed = resolve.(picks[:embed])
      folder = resolve.(picks[:folder])

      base = %{
        release: release,
        choices: choices,
        pick: %{embed: embed, folder: folder},
        needs_pick: false,
        files: [],
        unwritable: [],
        unchanged: 0,
        notices: [],
        folder: []
      }

      {:ok, planned_apart(base, release, embed, folder)}
    end
  end

  defp planned_apart(base, release, embed, folder) do
    embed_cover = embed && cover_of(release.id, embed)
    folder_cover = folder && cover_of(release.id, folder)

    folders =
      files(release.id)
      |> Enum.group_by(&Path.dirname(path(&1)))
      |> Enum.sort_by(&elem(&1, 0))

    {steps, notices} =
      if folder_cover do
        {_image, cover} = folder_cover

        folders
        |> Enum.map(fn {dir, _} -> folder_steps(dir, cover, elem(folder_cover, 0), true) end)
        |> Enum.reduce({[], []}, fn {s, n}, {steps, notices} -> {steps ++ s, notices ++ n} end)
      else
        {[], []}
      end

    entries =
      if embed_cover do
        {_image, cover} = embed_cover

        for {_dir, files} <- folders,
            file <- files,
            entry = file_entry(file, cover, true),
            entry != nil,
            do: entry
      else
        []
      end

    plan = Tagging.split_writable(entries)
    total = if embed_cover, do: folders |> Enum.map(&length(elem(&1, 1))) |> Enum.sum(), else: 0

    %{
      base
      | files: plan.files,
        unwritable: plan.unwritable,
        unchanged: total - length(entries),
        notices: plan.notices ++ notices,
        folder: steps
    }
  end

  defp cover_of(release_id, sha) do
    {:ok, image} = locate(release_id, sha)
    stored = Store.put(image)
    {image, Repo.get!(Image, stored)}
  end

  @doc "Records an approved split fix (`plan_picks/3`) as an Artwork Change and queues writing it."
  def apply_picks(%Scope{} = scope, release_id, %{} = picks) do
    with {:ok, plan} <- plan_picks(scope, release_id, picks) do
      if plan.files == [] and plan.unwritable == [] and plan.folder == [] do
        {:error, :nothing_to_do}
      else
        Tagging.record_change(scope, plan,
          kind: :artwork,
          summary: "#{plan.release.title}: #{summary_of(picks)}",
          release_id: release_id,
          label: plan.release.title,
          details: %{"folder" => plan.folder}
        )
      end
    end
  end

  defp summary_of(%{embed: e, folder: f}) when e != nil and f != nil, do: "front cover"
  defp summary_of(%{embed: e}) when e != nil, do: "embedded cover"
  defp summary_of(_picks), do: "folder cover"

  defp planned(base, release, source, picked?) do
    {:ok, image} = locate(release.id, source)
    sha = Store.put(image)
    cover = Repo.get!(Image, sha)

    folders =
      files(release.id)
      |> Enum.group_by(&Path.dirname(path(&1)))
      |> Enum.sort_by(&elem(&1, 0))

    {steps, notices} =
      folders
      |> Enum.map(fn {dir, _files} -> folder_steps(dir, cover, image, picked?) end)
      |> Enum.reduce({[], []}, fn {s, n}, {steps, notices} -> {steps ++ s, notices ++ n} end)

    entries =
      for {_dir, files} <- folders,
          file <- files,
          entry = file_entry(file, cover, picked?),
          entry != nil,
          do: entry

    plan = Tagging.split_writable(entries)
    total = folders |> Enum.map(&length(elem(&1, 1))) |> Enum.sum()

    %{
      base
      | files: plan.files,
        unwritable: plan.unwritable,
        unchanged: total - length(entries),
        notices: plan.notices ++ notices,
        folder: steps
    }
  end

  # The picked image's bytes: kept already (an edition's cover), or from a
  # folder image or an embedded picture.
  @doc """
  Keeps a copy of one of the Release's own pictures in the `Store`, found
  in its folders or files, so it can be shown at full size. Reads only.
  """
  def keep(release_id, sha) do
    with {:ok, image} <- locate(release_id, sha), do: {:ok, Store.put(image)}
  end

  defp locate(release_id, sha) do
    with {:error, _} <- Store.read(sha), do: find(release_id, sha)
  end

  defp find(release_id, sha) do
    files = files(release_id)

    from_folder =
      files
      |> Enum.map(&Path.dirname(path(&1)))
      |> Enum.uniq()
      |> Enum.flat_map(fn dir -> Enum.map(Artwork.candidates(dir), &Path.join(dir, &1)) end)
      |> Enum.find_value(fn path ->
        with {:ok, image} <- File.read(path),
             true <- Image.sha256(image) == sha,
             do: image,
             else: (_ -> nil)
      end)

    image =
      from_folder ||
        Enum.find_value(files, fn file ->
          with {:ok, pictures} <- Pictures.of(path(file)),
               %{} <- Enum.find(pictures, &(&1["sha256"] == sha)),
               {:ok, image} <- Store.read(sha) do
            image
          else
            _ -> nil
          end
        end)

    if image, do: {:ok, image}, else: {:error, :not_found}
  end

  defp folder_steps(dir, cover, image, picked?) do
    images =
      for name <- Artwork.candidates(dir),
          {:ok, bytes} <- [File.read(Path.join(dir, name))] do
        {name, Image.measure(bytes)}
      end

    {_mime, ext} = Store.kind(image)
    # A smaller copy of the picked picture is upgraded.
    smaller? = fn {_name, other} -> area(other) < area(cover) end
    covers = Enum.filter(images, fn {name, _} -> stem(name) == "cover" end)
    shown = fn {_name, other} -> Image.same_picture?(other, cover) end

    steps =
      cond do
        images == [] ->
          [%{"path" => Path.join(dir, "cover.#{ext}"), "from" => nil, "to" => cover.sha256}]

        picked? and covers != [] and not Enum.all?(covers, &(shown.(&1) and not smaller?.(&1))) ->
          {name, old} = Enum.reject(covers, &(shown.(&1) and not smaller?.(&1))) |> hd()
          new_name = Path.rootname(name) <> "." <> ext

          if String.downcase(Path.extname(name)) in [".#{ext}", if(ext == "jpg", do: ".jpeg")] do
            [%{"path" => Path.join(dir, name), "from" => old.sha256, "to" => cover.sha256}]
          else
            [
              %{"path" => Path.join(dir, name), "from" => old.sha256, "to" => nil},
              %{"path" => Path.join(dir, new_name), "from" => nil, "to" => cover.sha256}
            ]
          end

        picked? and not Enum.any?(images, shown) ->
          [%{"path" => Path.join(dir, "cover.#{ext}"), "from" => nil, "to" => cover.sha256}]

        true ->
          []
      end

    # Other folder images still showing another picture are left alone.
    written = MapSet.new(steps, &Path.basename(&1["path"]))

    notices =
      for {name, other} <- images,
          picked?,
          not MapSet.member?(written, name),
          not Image.same_picture?(other, cover),
          do: "#{name} in #{Path.basename(dir)} shows another picture; it's left as it is."

    {steps, notices}
  end

  defp stem(name), do: name |> Path.rootname() |> String.downcase()

  defp file_entry(file, cover, picked?) do
    with {:ok, before} <- Pictures.of(path(file)),
         after_ when after_ != before <- pictures_after(before, cover, file, picked?) do
      file
      |> Tagging.build_entry(Tagging.file_values(file), %{})
      |> Map.put(:fields, %{front_cover: {Pictures.describe(before), Pictures.describe(after_)}})
      |> Map.update!(:instructions, &Map.merge(&1, %{pictures: after_, pictures_before: before}))
    else
      _ -> nil
    end
  end

  defp pictures_after(before, cover, file, picked?) do
    current = Pictures.cover(before)
    current_image = current && (Repo.get(Image, current["sha256"]) || measure(current))
    same? = current && Image.same_picture?(current_image, cover)
    target = min(long_side(cover), Artwork.embed_size(file.codec))

    cond do
      current == nil ->
        [embedded(cover, file)]

      # A picked, larger copy of the same picture upgrades a smaller one.
      same? and picked? and long_side(current_image) < target ->
        [embedded(cover, file) | Enum.reject(before, &(&1 == current))]

      same? and current["type"] != Pictures.front() ->
        Enum.map(before, &if(&1 == current, do: Map.put(&1, "type", Pictures.front()), else: &1))

      same? ->
        before

      true ->
        [
          embedded(cover, file)
          | Enum.reject(before, &(&1 == current or &1["type"] == Pictures.front()))
        ]
    end
  end

  defp long_side(image), do: max(image.width || 0, image.height || 0)

  defp measure(picture) do
    {:ok, image} = Store.read(picture["sha256"])
    Image.measure(image)
  end

  defp embedded(cover, file) do
    sha = Store.embeddable(cover.sha256, Artwork.embed_size(file.codec)) || cover.sha256
    {:ok, image} = Store.read(sha)
    {mime, _ext} = Store.kind(image)
    %{"type" => Pictures.front(), "mime" => mime, "description" => "", "sha256" => sha}
  end

  defp files(release_id) do
    Repo.all(
      from f in AudioFile,
        join: t in Track,
        on: f.track_id == t.id,
        where: t.release_id == ^release_id and is_nil(f.missing_since),
        order_by: [t.disc_number, t.track_number, f.relative_path],
        preload: :storage_root
    )
  end

  defp path(file), do: Path.join(file.storage_root.path, file.relative_path)

  @doc """
  Plans adding the edition's other images of the types asked for (decision
  9): each written to the Release's folder under the name Picard gives it,
  downloaded only when written. Never embedded.
  """
  def plan_extras(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Release{} = release <- Repo.get(Release, release_id) || {:error, :not_found},
         %Check{folders: [first | _], extras: extras} <-
           Repo.get(Check, release_id) || {:error, :not_found} do
      {:ok,
       %{
         release: release,
         files: [],
         unwritable: [],
         unchanged: 0,
         notices: [],
         extras: extras,
         folder:
           for extra <- extras do
             %{
               "path" => Path.join(first["path"], extra["name"]),
               "from" => nil,
               "to" => nil,
               "download" => extra["url"]
             }
           end
       }}
    end
  end

  @doc "Records adding the edition's other images as an Artwork Change."
  def apply_extras(%Scope{} = scope, release_id) do
    with {:ok, plan} <- plan_extras(scope, release_id) do
      if plan.folder == [] do
        {:error, :nothing_to_do}
      else
        names = plan.extras |> Enum.map(&Path.rootname(&1["name"])) |> Enum.join(", ")

        Tagging.record_change(scope, plan,
          kind: :artwork,
          summary: "#{plan.release.title}: #{names}",
          release_id: release_id,
          label: plan.release.title,
          details: %{"folder" => plan.folder}
        )
      end
    end
  end

  @doc "Records an approved fix as an Artwork Change and queues writing it."
  def apply(%Scope{} = scope, release_id, pick \\ nil) do
    with {:ok, plan} <- plan(scope, release_id, pick) do
      cond do
        plan.needs_pick ->
          {:error, :needs_pick}

        plan.files == [] and plan.unwritable == [] and plan.folder == [] ->
          {:error, :nothing_to_do}

        true ->
          Tagging.record_change(scope, plan,
            kind: :artwork,
            summary: "#{plan.release.title}: front cover",
            release_id: release_id,
            label: plan.release.title,
            details: %{"folder" => plan.folder}
          )
      end
    end
  end
end
