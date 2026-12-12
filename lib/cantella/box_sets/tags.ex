defmodule Cantella.BoxSets.Tags do
  @moduledoc false
  # Writing a box into its files' tags: Grouping is the box's name, and the
  # catalogue number is the box's. The box wins over what a tag says now;
  # albums keep their own titles and disc numbers. Nothing is written until
  # the plan is approved.

  import Ecto.Query

  alias Cantella.{Authorization, Repo, Tagging}
  alias Cantella.Accounts.Scope
  alias Cantella.BoxSets.BoxSet
  alias Cantella.Catalogue.{Release, Track}
  alias Cantella.Library.AudioFile
  alias Cantella.Tagging.{Locks, Pending}

  def values(%BoxSet{} = box) do
    number = box.catalog_number || (box.facts || %{})["catalog_number"]

    if number in [nil, ""],
      do: %{grouping: box.name},
      else: %{grouping: box.name, catalog_number: number}
  end

  def plan(%Scope{} = scope, %BoxSet{} = box) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      files = files(box)
      locks = files |> Enum.map(& &1.track.release_id) |> Enum.uniq() |> Locks.for_releases()
      wanted = values(box)

      {entries, locked} =
        Pending.preloaded(Enum.map(files, & &1.id), fn ->
          Enum.reduce(files, {[], 0}, &entry(&1, wanted, locks, &2))
        end)

      if entries == [] do
        {:error, :unchanged}
      else
        plan = Tagging.split_writable(Enum.reverse(entries))

        notices =
          if locked > 0,
            do: plan.notices ++ ["#{locked} file(s) keep a locked value."],
            else: plan.notices

        {:ok, Map.merge(plan, %{notices: notices, unchanged: length(files) - length(entries)})}
      end
    end
  end

  def write(%Scope{} = scope, %BoxSet{} = box, plan) do
    Tagging.record_change(scope, plan,
      kind: :bulk_edit,
      summary: "#{box.name} written into the tags as a box set",
      artist_id: box.artist_id,
      details: %{"box_set_id" => box.id},
      label: box.name
    )
  end

  defp entry(file, wanted, locks, {entries, locked}) do
    current = Tagging.file_values(file)

    differs =
      Map.filter(wanted, fn {field, value} -> not Tagging.same_value?(current[field], value) end)

    changed = Map.reject(differs, fn {field, _} -> locked?(locks, file, field) end)
    locked = if map_size(changed) < map_size(differs), do: locked + 1, else: locked

    if changed == %{},
      do: {entries, locked},
      else: {[Tagging.build_entry(file, current, changed) | entries], locked}
  end

  defp locked?(locks, file, field) do
    %{release: release} = Map.get(locks, file.track.release_id, %{release: %{}})
    Map.has_key?(release, field)
  end

  defp files(box) do
    Repo.all(
      from f in AudioFile,
        join: t in Track,
        on: f.track_id == t.id,
        join: r in Release,
        on: r.id == t.release_id,
        where: r.box_set_id == ^box.id and is_nil(f.missing_since) and is_nil(f.recycled_at),
        order_by: f.relative_path,
        preload: [:storage_root, :track]
    )
  end
end
