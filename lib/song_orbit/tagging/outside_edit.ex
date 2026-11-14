defmodule SongOrbit.Tagging.OutsideEdit do
  @moduledoc """
  Edits made in other tools, found when a Scan reads a file again, are
  recorded as Tag Changes (ADR-0009): the file is the truth, but the edit
  is never silent, gets a field diff and can be undone like any other.

  Outside edits to the same Release within a few minutes are one Tag
  Change, so retagging an album elsewhere reads as one change.
  """

  import Ecto.Query

  alias SongOrbit.{Repo, Tagging}
  alias SongOrbit.Catalogue.Track
  alias SongOrbit.Library.AudioFile
  alias SongOrbit.Tagging.{Pending, Profile, TagChange, TagChangeFile}
  alias SongOrbit.TagSnapshots.TagSnapshot

  @window_minutes 10

  @doc """
  Records that `before` (the Audio File as last read) became `after` (just
  read, its new Tag Snapshot `snapshot`) outside SongOrbit. Returns the
  Tag Change's id.
  """
  def record!(%AudioFile{} = before, %AudioFile{} = after_read, %TagSnapshot{} = snapshot) do
    old = Tagging.tag_values(before)
    new = Tagging.tag_values(after_read)

    changed =
      for {field, value} <- new,
          not Tagging.same_value?(value, old[field]),
          into: %{},
          do: {field, value}

    release_id =
      before.track_id &&
        Repo.one(from t in Track, where: t.id == ^before.track_id, select: t.release_id)

    change = open_change(release_id, before) |> with_fields(Map.keys(changed))

    Repo.insert!(%TagChangeFile{
      tag_change_id: change.id,
      audio_file_id: before.id,
      tag_format: Profile.tag_format(before.format),
      fields:
        Map.new(changed, fn {field, value} ->
          {field,
           %{"old" => Tagging.shown(field, old[field]), "new" => Tagging.shown(field, value)}}
        end),
      changes: Pending.encode(changed),
      previous: Pending.encode(Map.take(old, Map.keys(changed))),
      instructions: %{"set" => %{}, "delete" => []},
      status: :written,
      before_snapshot_id: snapshot_of(before),
      after_snapshot_id: snapshot.id
    })

    Tagging.broadcast_change(change)
    change.id
  end

  defp open_change(release_id, file) do
    since = DateTime.add(DateTime.utc_now(), -@window_minutes, :minute)

    query =
      from c in TagChange,
        where: c.kind == :outside_edit and c.inserted_at > ^since,
        order_by: [desc: c.inserted_at],
        limit: 1

    query =
      if release_id,
        do: where(query, [c], c.release_id == ^release_id),
        else:
          where(
            query,
            [c],
            is_nil(c.release_id) and
              c.id in subquery(
                from f in TagChangeFile,
                  where: f.audio_file_id == ^file.id,
                  select: f.tag_change_id
              )
          )

    Repo.one(query) ||
      Repo.insert!(%TagChange{
        kind: :outside_edit,
        status: :completed,
        summary: "",
        release_id: release_id
      })
  end

  # The summary lists every field the grouped edits touched.
  defp with_fields(change, fields) do
    existing =
      Repo.all(from f in TagChangeFile, where: f.tag_change_id == ^change.id, select: f.fields)
      |> Enum.flat_map(&Map.keys/1)
      |> Enum.map(&String.to_existing_atom/1)

    all = Enum.uniq(existing ++ fields)
    order = Tagging.release_fields() ++ Tagging.track_fields()

    labels =
      all
      |> Enum.sort_by(fn f -> Enum.find_index(order, &(&1 == f)) end)
      |> Enum.map(&Tagging.label/1)

    name = (change.release_id && Repo.get(SongOrbit.Catalogue.Release, change.release_id)) || nil
    what = if labels == [], do: "other tags", else: Enum.join(labels, ", ")
    summary = "#{(name && name.title) || "A file"}: changed outside SongOrbit (#{what})"

    change |> Ecto.Changeset.change(summary: summary) |> Repo.update!()
  end

  defp snapshot_of(file) do
    Repo.one(
      from s in TagSnapshot,
        where: s.audio_file_id == ^file.id and s.file_hash == ^file.file_hash,
        order_by: [desc: s.inserted_at],
        limit: 1,
        select: s.id
    )
  end
end
