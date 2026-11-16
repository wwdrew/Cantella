defmodule SongOrbit.Artwork.Fix do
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

  alias SongOrbit.{Artwork, Authorization, Repo, Tagging}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Artwork.{Check, Image, Pictures, Store}
  alias SongOrbit.Catalogue.{Release, Track}
  alias SongOrbit.Library.AudioFile

  @doc """
  The pictures a Release's images show, to pick from when they disagree:
  `[%{sha256, members, width, height, where}]`: each picture's largest
  copy, every copy's SHA-256, and where they are.
  """
  def choices(release_id) do
    case Repo.get(Check, release_id) do
      %Check{folders: folders} ->
        located =
          for folder <- folders,
              {image, where} <-
                Enum.map(folder["images"], &{&1, &1["name"]}) ++
                  Enum.map(folder["embedded"], &{&1, "embedded in #{&1["count"]}"}) do
            {Repo.get(Image, image["sha256"]), where}
          end
          |> Enum.reject(&is_nil(elem(&1, 0)))

        located
        |> Enum.map(&elem(&1, 0))
        |> Image.pictures()
        |> Enum.map(fn group ->
          best = Enum.max_by(group, &((&1.width || 0) * (&1.height || 0)))
          shas = MapSet.new(group, & &1.sha256)

          %{
            sha256: best.sha256,
            members: Enum.map(group, & &1.sha256),
            width: best.width,
            height: best.height,
            where: for({image, where} <- located, image.sha256 in shas, uniq: true, do: where)
          }
        end)

      nil ->
        []
    end
  end

  @doc """
  Plans fixing a Release's cover, with `pick` (an image's SHA-256) when its
  images disagree. A Tagging plan plus `folder` steps, `choices`, and
  `needs_pick` when there's no one answer.
  """
  def plan(%Scope{} = scope, release_id, pick \\ nil) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Release{} = release <- Repo.get(Release, release_id) || {:error, :not_found} do
      choices = choices(release_id)

      source =
        cond do
          # The pick may name any copy of a picture; it stands for its largest.
          pick -> Enum.find(choices, &(pick in &1.members))
          length(choices) == 1 -> hd(choices)
          true -> nil
        end

      base = %{
        release: release,
        choices: choices,
        pick: source && source.sha256,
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

  defp planned(base, release, source, picked?) do
    {:ok, image} = locate(release.id, source.sha256)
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
          entry = file_entry(file, cover),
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

  # The picked image's bytes, from a folder image or an embedded picture.
  defp locate(release_id, sha) do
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
    covers = Enum.filter(images, fn {name, _} -> stem(name) == "cover" end)
    shown = fn {_name, other} -> Image.same_picture?(other, cover) end

    steps =
      cond do
        images == [] ->
          [%{"path" => Path.join(dir, "cover.#{ext}"), "from" => nil, "to" => cover.sha256}]

        picked? and covers != [] and not Enum.all?(covers, shown) ->
          {name, old} = Enum.reject(covers, shown) |> hd()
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

  defp file_entry(file, cover) do
    with {:ok, before} <- Pictures.of(path(file)),
         after_ when after_ != before <- pictures_after(before, cover, file) do
      file
      |> Tagging.build_entry(Tagging.file_values(file), %{})
      |> Map.put(:fields, %{front_cover: {Pictures.describe(before), Pictures.describe(after_)}})
      |> Map.update!(:instructions, &Map.merge(&1, %{pictures: after_, pictures_before: before}))
    else
      _ -> nil
    end
  end

  defp pictures_after(before, cover, file) do
    current = Pictures.cover(before)

    same? =
      current &&
        Image.same_picture?(Repo.get(Image, current["sha256"]) || measure(current), cover)

    cond do
      current == nil ->
        [embedded(cover, file)]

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
