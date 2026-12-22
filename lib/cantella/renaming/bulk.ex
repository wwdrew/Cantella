defmodule Cantella.Renaming.Bulk do
  @moduledoc """
  Renaming many Releases at once: every Release whose files aren't where
  their Naming Pattern puts them, each with what would change, then one
  Rename apiece for the ones the person approves. Each is undone like any
  other Rename.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, Renaming, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release

  @doc """
  The Releases with files to rename: `[%{release, plan}]`, by artist then
  title. A Release whose plan would move nothing is left out.
  """
  def needing(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok,
       Repo.all(from r in Release, select: r.id)
       |> Enum.flat_map(&planned(scope, &1))
       |> Enum.sort_by(&{&1.release.artist && &1.release.artist.name, &1.release.title})}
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

  @doc """
  Queues a Rename for each Release in `ids`, planned afresh so what's done
  is what the files need now. `{:ok, started}` is how many were queued.
  """
  def start(%Scope{} = scope, ids) when is_list(ids) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      started =
        for id <- ids,
            %{release: release, plan: plan} <- planned(scope, id),
            {:ok, _rename} <- [Renaming.create(scope, release, plan)],
            do: id

      {:ok, length(started)}
    end
  end
end
