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

  alias Cantella.{Authorization, Catalogue, Discogs, MusicBrainz, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.BoxSets.{BoxSet, Dismissal, Tags}
  alias Cantella.Catalogue.{MissingTracks, Names, Release, ReleaseDetails, Track}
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

  @doc """
  The folder an album's file is in, looking past a CD or Disc folder, and
  past a bare number inside one ("CD1/1/").
  """
  def album_folder(relative_path) do
    folder = Path.dirname(relative_path)
    parent = Path.dirname(folder)

    cond do
      Path.basename(folder) =~ @disc_folder ->
        parent

      Path.basename(folder) =~ ~r/^\d{1,2}$/ and Path.basename(parent) =~ @disc_folder ->
        Path.dirname(parent)

      true ->
        folder
    end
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
         true <- length(chosen) >= 2 || {:error, "Choose two or more albums."},
         true <-
           length(chosen) == length(Enum.uniq(release_ids)) ||
             {:error,
              "Some of those albums are spread over more than one folder, so they can't go in a box."} do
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
        recatalogue(release_ids)
        broadcast()
        {:ok, box}

      {:error, _} ->
        {:error, "There's already a box set in that folder."}
    end
  end

  @doc "Ungroups a box; its albums stay, and its folder isn't suggested again."
  def remove(%Scope{} = scope, %BoxSet{} = box) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      ids = Repo.all(from r in Release, where: r.box_set_id == ^box.id, select: r.id)
      Repo.delete!(%BoxSet{id: box.id})
      :ok = dismiss(scope, box.folder)
      recatalogue(ids)
      broadcast()
      :ok
    end
  end

  # Being boxed changes what counts as one album, so look again.
  defp recatalogue(release_ids), do: Enum.each(release_ids, &Catalogue.recatalogue_release!/1)

  @doc false
  # What a boxed file's Release is grouped by, or nil outside any box.
  def key_for(relative_path, album_key) do
    folder = album_folder(relative_path)

    if Enum.any?(Repo.all(from b in BoxSet, select: b.folder), &inside?(folder, &1)),
      do: "box:#{folder}|#{album_key}"
  end

  ## Naming the box in the tags

  @doc """
  What writing the box into its files' tags would change (its name as the
  Grouping, and its catalogue number), to preview before `write_tags/3`.
  `{:error, :unchanged}` when every file already says so.
  """
  defdelegate tag_plan(scope, box), to: Tags, as: :plan

  @doc "Records an approved plan as one Tag Change and queues writing it."
  defdelegate write_tags(scope, box, plan), to: Tags, as: :write

  ## Matching the box as a whole

  @doc """
  The releases its albums' own tags name, most common first, as
  `[%{source, id, albums}]`: likely to be the box's.
  """
  def offers(%BoxSet{} = box) do
    for {source, field} <- [{"musicbrainz", :musicbrainz_id}, {"discogs", :discogs_release_id}],
        {id, albums} <- box.releases |> Enum.map(&Map.get(&1, field)) |> Enum.frequencies(),
        id != nil do
      %{source: source, id: id, albums: albums}
    end
    |> Enum.sort_by(&(-&1.albums))
  end

  @doc "Matches the box to the Discogs or MusicBrainz release at a pasted link."
  def link(%Scope{} = scope, %BoxSet{} = box, url) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, source, id} <- parse(url),
         {:ok, facts} <- fetch(source, id) do
      box
      |> Ecto.Changeset.change(source: source, external_id: id, facts: facts)
      |> Repo.update!()

      linked_changed()
      :ok
    end
  end

  def unlink(%Scope{} = scope, %BoxSet{} = box) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      box |> Ecto.Changeset.change(source: nil, external_id: nil, facts: nil) |> Repo.update!()
      linked_changed()
      :ok
    end
  end

  defp linked_changed do
    Discogs.broadcast()
    MusicBrainz.broadcast()
  end

  @uuid "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"

  defp parse(url) do
    url = String.trim(url || "")

    cond do
      match = Regex.run(~r/discogs\.com\/(?:[a-z]{2}\/)?release\/(\d+)/i, url) ->
        {:ok, "discogs", Enum.at(match, 1)}

      match = Regex.run(Regex.compile!("musicbrainz\\.org/release/(#{@uuid})", "i"), url) ->
        {:ok, "musicbrainz", match |> Enum.at(1) |> String.downcase()}

      true ->
        {:error, "Paste a Discogs or MusicBrainz release link."}
    end
  end

  defp fetch("discogs", id),
    do: facts_of(ReleaseDetails.discogs(id), &Cantella.Discogs.Facts.facts/1, "Discogs")

  defp fetch("musicbrainz", id),
    do:
      facts_of(
        ReleaseDetails.musicbrainz(id),
        &Cantella.MusicBrainz.Facts.facts/1,
        "MusicBrainz"
      )

  defp facts_of({:ok, release}, facts, name) do
    case facts.(release) do
      %{"tracks" => [_ | _]} = found -> {:ok, found}
      _ -> {:error, "#{name} lists no tracks for that release."}
    end
  end

  defp facts_of({:error, :not_configured}, _, name), do: {:error, "#{name} isn't connected."}
  defp facts_of({:error, _}, _, name), do: {:error, "#{name} couldn't give that release."}

  @doc "Whether this Release's box is matched, so the box speaks for it."
  def matched?(%Release{box_set_id: nil}), do: false

  def matched?(%Release{box_set_id: id}),
    do: Repo.exists?(from b in BoxSet, where: b.id == ^id and not is_nil(b.external_id))

  @doc """
  What the box's track list has that its albums don't: `[%{disc, number,
  title, release_id}]`. A whole album that's missing is one entry with no
  `release_id`.
  """
  def missing(%BoxSet{facts: %{"tracks" => listed}} = box) do
    held = box.id |> held() |> Enum.map(&MissingTracks.keyed/1)

    listed
    |> Enum.map(
      &MissingTracks.keyed(%{
        disc: &1["disc"] || 1,
        number: &1["number"],
        title: &1["title"],
        release_id: nil
      })
    )
    |> Enum.group_by(& &1.disc)
    |> Enum.sort()
    |> Enum.flat_map_reduce(held, &missing_on_disc/2)
    |> elem(0)
    |> Enum.map(&Map.take(&1, [:disc, :number, :title, :release_id]))
  end

  def missing(_box), do: []

  # A disc is the album holding most of its titles. Each held track answers
  # for one listed track, its own album's first.
  defp missing_on_disc({disc, tracks}, held) do
    album =
      held
      |> Enum.group_by(& &1.release_id)
      |> Enum.map(fn {id, theirs} ->
        {id, Enum.count(tracks, fn t -> Enum.any?(theirs, &same?(t, &1)) end)}
      end)
      |> Enum.max_by(&elem(&1, 1), fn -> {nil, 0} end)
      |> case do
        {_, 0} -> nil
        {id, _} -> id
      end

    {own, others} = Enum.split_with(held, &(&1.release_id == album))

    {unmatched, left} =
      Enum.reduce(tracks, {[], own ++ others}, fn track, {unmatched, left} ->
        case Enum.find_index(left, &same?(track, &1)) do
          nil -> {[%{track | release_id: album} | unmatched], left}
          at -> {unmatched, List.delete_at(left, at)}
        end
      end)

    {report(disc, tracks, Enum.reverse(unmatched), held), left}
  end

  # A disc with nothing held is one line, unless its songs are all held
  # anyway (the DVD copy of a CD).
  defp report(disc, tracks, unmatched, held) do
    known = Enum.count(tracks, fn t -> Enum.any?(held, &same?(t, &1)) end)

    cond do
      length(unmatched) < length(tracks) or length(tracks) < 2 ->
        unmatched

      known >= length(tracks) * 0.8 ->
        []

      true ->
        names = tracks |> Enum.take(3) |> Enum.map_join(", ", & &1.title)

        [
          %{
            disc: disc,
            number: nil,
            title: "All #{length(tracks)} tracks of disc #{disc} (#{names}…)",
            release_id: nil
          }
        ]
    end
  end

  defp same?(%{key: ""}, _held), do: false

  defp same?(listed, held),
    do:
      listed.key == held.key or
        (String.length(listed.key) > 7 and String.jaro_distance(listed.key, held.key) >= 0.95) or
        listed.bare == held.bare

  defp held(box_id) do
    Repo.all(
      from r in Release,
        join: t in Track,
        on: t.release_id == r.id,
        join: f in AudioFile,
        on: f.track_id == t.id and is_nil(f.missing_since) and is_nil(f.recycled_at),
        where: r.box_set_id == ^box_id,
        distinct: t.id,
        select: %{release_id: r.id, title: t.title}
    )
  end

  @doc "Every matched box's missing tracks, by Release, for the albums in them."
  def missing_by_release do
    Repo.all(from b in BoxSet, where: not is_nil(b.external_id))
    |> Enum.flat_map(&missing/1)
    |> Enum.reject(&is_nil(&1.release_id))
    |> Enum.group_by(& &1.release_id, &Map.delete(&1, :release_id))
  end

  @doc "Releases whose box is matched."
  def matched_release_ids do
    Repo.all(
      from r in Release,
        join: b in BoxSet,
        on: b.id == r.box_set_id,
        where: not is_nil(b.external_id),
        select: r.id
    )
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
