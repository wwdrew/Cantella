defmodule Cantella.BoxSets do
  @moduledoc """
  Box sets: one boxed product holding several albums with their own names,
  such as Pink Floyd's Oh By The Way. One long title over several discs is
  an ordinary Release, not a box.

  The albums stay separate Releases. A box is its folder: every Release
  whose files are all inside it belongs to the box, whatever its tags say,
  so a boxed copy never stands in for one held on its own. Cantella
  suggests a box for a folder of albums sharing a catalogue number, and
  never makes one without a User saying so. Kept in the database.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.BoxSets.{BoxSet, Dismissal}
  alias Cantella.Catalogue.{Names, Release, Track}
  alias Cantella.Library.AudioFile

  @disc_folder ~r/^(cd|disc|disk)\s*[-_ ]?\d+/i

  ## Reading

  @doc "Every box, by name, each with its Releases (with their artists)."
  def list(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok, BoxSet |> order_by(:name) |> Repo.all() |> with_releases()}
    end
  end

  def get(%Scope{} = scope, id) do
    with :ok <- Authorization.authorize(scope, :view_library),
         {:ok, id} <- Ecto.UUID.cast(id),
         %BoxSet{} = box <- Repo.get(BoxSet, id) do
      {:ok, hd(with_releases([box]))}
    else
      {:error, :unauthorized} = error -> error
      _ -> {:error, :not_found}
    end
  end

  @doc "An Artist's boxes: those credited to them, or holding any album of theirs."
  def for_artist(artist_id) do
    held = from r in Release, where: r.artist_id == ^artist_id and not is_nil(r.box_set_id)

    Repo.all(
      from b in BoxSet,
        where: b.artist_id == ^artist_id or b.id in subquery(select(held, [r], r.box_set_id)),
        order_by: b.name
    )
    |> with_releases()
  end

  @doc "The boxes holding an album of this Release Group."
  def holding_album(nil), do: []

  def holding_album(release_group_id) do
    Repo.all(
      from r in Release,
        join: b in BoxSet,
        on: b.id == r.box_set_id,
        where: r.release_group_id == ^release_group_id,
        order_by: b.name,
        select: {b, r.id}
    )
  end

  defp with_releases(boxes) do
    ids = Enum.map(boxes, & &1.id)

    releases =
      Repo.all(
        from r in Release,
          where: r.box_set_id in ^ids,
          order_by: [asc_nulls_last: r.year, asc: r.title],
          preload: :artist
      )
      |> Enum.group_by(& &1.box_set_id)

    Enum.map(boxes, &%{&1 | releases: Map.get(releases, &1.id, [])})
  end

  ## Suggesting

  @doc """
  Folders that look like a box: two or more albums with their own names,
  each in its own folder, all sharing one catalogue number. `[%{folder,
  name, catalog_number, artist_id, releases: [%{id, title}]}]`.
  """
  def suggestions do
    dismissed = Repo.all(from d in Dismissal, select: d.folder) |> MapSet.new()
    boxed = Repo.all(from b in BoxSet, select: b.folder) |> MapSet.new()

    placed()
    |> Enum.group_by(& &1.parent)
    |> Enum.reject(fn {folder, _} ->
      folder in [".", ""] or MapSet.member?(dismissed, folder) or MapSet.member?(boxed, folder)
    end)
    |> Enum.flat_map(fn {folder, releases} -> suggestion(folder, releases) end)
    |> Enum.sort_by(&String.downcase(&1.name))
  end

  # Everything in the folder must share the catalogue number, so a general
  # folder like Collections is never taken for a box.
  defp suggestion(folder, releases) do
    catalogs = releases |> Enum.map(&catalog(&1.catalog_number)) |> Enum.uniq()

    with [catalog] when catalog != nil <- catalogs,
         true <- Enum.all?(releases, &is_nil(&1.box_set_id)),
         [_, _ | _] <- Enum.uniq_by(releases, &Names.key(&1.title)),
         [_, _ | _] <- releases |> Enum.flat_map(& &1.folders) |> Enum.uniq() do
      number = hd(releases).catalog_number

      [
        %{
          folder: folder,
          name: box_name(folder, number),
          catalog_number: number,
          artist_id: one(Enum.map(releases, & &1.artist_id)),
          releases: releases |> Enum.map(&Map.take(&1, [:id, :title])) |> Enum.sort_by(& &1.title)
        }
      ]
    else
      _ -> []
    end
  end

  defp catalog(nil), do: nil

  defp catalog(number),
    do: number |> String.downcase() |> String.replace(~r/\s+/, "") |> blank_to_nil()

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp box_name(folder, number) do
    name = Path.basename(folder)

    case String.replace(name, ~r/\s*[\(\[]#{Regex.escape(number)}[\)\]]\s*$/i, "") do
      "" -> name
      stripped -> stripped
    end
  end

  # Each Release whose present files all sit in album folders under one
  # parent folder.
  defp placed do
    Repo.all(
      from r in Release,
        join: t in Track,
        on: t.release_id == r.id,
        join: f in AudioFile,
        on: f.track_id == t.id,
        where: is_nil(f.missing_since),
        select: {map(r, [:id, :title, :artist_id, :catalog_number, :box_set_id]), f.relative_path}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.flat_map(fn {release, paths} ->
      folders = paths |> Enum.map(&album_folder/1) |> Enum.uniq()

      case folders |> Enum.map(&Path.dirname/1) |> Enum.uniq() do
        [parent] -> [Map.merge(release, %{parent: parent, folders: folders})]
        _ -> []
      end
    end)
  end

  @doc "The folder an album's file is in, looking past a CD or Disc folder."
  def album_folder(relative_path) do
    folder = Path.dirname(relative_path)

    if Path.basename(folder) =~ @disc_folder, do: Path.dirname(folder), else: folder
  end

  ## Changing

  @doc "Makes the box suggested for `folder`."
  def confirm(%Scope{} = scope, folder) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %{} = found <- Enum.find(suggestions(), &(&1.folder == folder)) || {:error, :not_found} do
      insert(found, Enum.map(found.releases, & &1.id))
    end
  end

  @doc "Says a suggested folder isn't a box; it isn't offered again."
  def dismiss(%Scope{} = scope, folder) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.insert!(%Dismissal{folder: folder}, on_conflict: :nothing)
      :ok
    end
  end

  @doc """
  Makes a box by hand from two or more Releases. Its folder is beside the
  first one's, named for the box, which is where renaming puts them.
  """
  def create(%Scope{} = scope, name, release_ids) do
    name = String.trim(name || "")

    with :ok <- Authorization.authorize(scope, :edit_library),
         true <- name != "" || {:error, "Give the box a name."},
         chosen = Enum.filter(placed(), &(&1.id in release_ids)),
         true <- length(chosen) >= 2 || {:error, "Choose two or more albums."} do
      number = one(Enum.map(chosen, & &1.catalog_number))
      parent = one(Enum.map(chosen, & &1.parent))

      folder =
        if parent && box_name(parent, number || "") == name do
          parent
        else
          first = Enum.min_by(chosen, & &1.parent)
          label = if number, do: "#{name} (#{number})", else: name
          Path.join(first.parent, String.replace(label, ~r/[\/\\:*?"<>|]+/, "_"))
        end

      insert(
        %{
          folder: folder,
          name: name,
          catalog_number: number,
          artist_id: one(Enum.map(chosen, & &1.artist_id))
        },
        Enum.map(chosen, & &1.id)
      )
    end
  end

  defp one(values) do
    case Enum.uniq(values) do
      [value] -> value
      _ -> nil
    end
  end

  defp insert(attrs, release_ids) do
    changeset =
      %BoxSet{}
      |> Ecto.Changeset.change(Map.take(attrs, [:folder, :name, :catalog_number, :artist_id]))
      |> Ecto.Changeset.unique_constraint(:folder)

    case Repo.insert(changeset) do
      {:ok, box} ->
        Repo.update_all(from(r in Release, where: r.id in ^release_ids),
          set: [box_set_id: box.id]
        )

        Repo.delete_all(from d in Dismissal, where: d.folder == ^box.folder)
        broadcast()
        {:ok, box}

      {:error, _} ->
        {:error, "There's already a box set in that folder."}
    end
  end

  @doc "Ungroups a box; its albums stay, and its folder isn't suggested again."
  def remove(%Scope{} = scope, %BoxSet{} = box) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.delete!(%BoxSet{id: box.id})
      :ok = dismiss(scope, box.folder)
      broadcast()
      :ok
    end
  end

  @doc """
  Puts every Release wholly inside a box's folder into it, as Releases
  catalogued since (a tag edit can make a new one) belong there too.
  """
  def sync! do
    case Repo.all(BoxSet) do
      [] ->
        :ok

      boxes ->
        placed = placed()

        for box <- boxes do
          ids =
            for release <- placed,
                release.box_set_id != box.id,
                Enum.all?(release.folders, &inside?(&1, box.folder)),
                do: release.id

          if ids != [],
            do:
              Repo.update_all(from(r in Release, where: r.id in ^ids), set: [box_set_id: box.id])
        end

        :ok
    end
  end

  defp inside?(folder, box), do: folder == box or String.starts_with?(folder, box <> "/")

  @doc """
  Where a boxed album's file goes, given where its Naming Pattern would put
  it: inside the box's folder, keeping the album's own folder and whatever
  is below it.
  """
  def within(%BoxSet{folder: folder}, album_title, path) do
    segments = Path.split(path)
    wanted = plain(album_title)

    at =
      segments
      |> Enum.drop(-1)
      |> Enum.with_index()
      |> Enum.filter(fn {segment, _} -> String.contains?(plain(segment), wanted) end)
      |> List.last()

    kept =
      case at do
        {_, index} -> Enum.drop(segments, index)
        nil -> Enum.take(segments, -2)
      end

    Path.join([folder | kept])
  end

  defp plain(text), do: text |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}]+/u, "")

  # The Albums and Artist pages listen for this.
  defp broadcast, do: Cantella.Activity.broadcast_change()
end
