defmodule Cantella.Renaming.Bulk do
  @moduledoc """
  Renaming many Releases at once: every Release whose files aren't where
  their Naming Pattern puts them, each with what would change, then one
  Rename apiece for the ones the person approves. Each is undone like any
  other Rename.

  Renaming is the last Stage (ADR-0015): names are built from the tags, so a
  Release with files or tags still to put right waits, and is only counted.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, Issues, Renaming, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release

  @doc """
  The Releases ready to rename: `{:ok, %{ready: [%{release, plan}], held:
  count}}`, by artist then title. A Release whose plan would move nothing is
  left out. `held` counts those with files to rename but an earlier Stage
  (files, tags) still to finish.
  """
  def needing(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      found =
        Repo.all(from r in Release, select: r.id)
        |> Enum.flat_map(&planned(scope, &1))

      {ready, held} = Enum.split_with(found, &ready?(scope, &1.release.id))

      {:ok,
       %{
         ready:
           Enum.sort_by(ready, &{&1.release.artist && &1.release.artist.name, &1.release.title}),
         held: length(held)
       }}
    end
  end

  defp planned(scope, id) do
    with {:ok, release} <- Catalogue.get_release(scope, id),
         {:ok, %{files: [_ | _]} = plan} <- Renaming.plan(scope, release) do
      [%{release: release, plan: plan}]
    else
      _ -> []
    end
  end

  # Nothing earlier to do: no files or tags problems, only (at most) finishing.
  defp ready?(scope, id) do
    case Issues.by_release(scope, [id]) do
      {:ok, []} -> true
      {:ok, [%{stage: :finishing}]} -> true
      _ -> false
    end
  end

  @doc """
  Queues a Rename for each Release in `ids`, planned afresh so what's done
  is what the files need now. `{:ok, started}` is how many were queued.
  """
  def start(%Scope{} = scope, ids) when is_list(ids) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      started =
        for id <- ids,
            %{release: release, plan: plan} <- planned(scope, id),
            ready?(scope, id),
            {:ok, _rename} <- [Renaming.create(scope, release, plan)],
            do: id

      {:ok, length(started)}
    end
  end
end
