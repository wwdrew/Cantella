defmodule Cantella.Splitting.Worker do
  @moduledoc """
  Carries out an approved split of a disc image into tracks. In the tags
  queue, so it never runs while tags are being written to the same files.
  """
  use Oban.Worker,
    queue: :tags,
    max_attempts: 1,
    unique: [
      period: :infinity,
      keys: [:release_id],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  alias Cantella.{Accounts, Catalogue, Repo, Splitting}
  alias Cantella.Accounts.Scope

  @impl true
  def perform(%Oban.Job{args: %{"release_id" => release_id, "user_id" => user_id}}) do
    scope = Scope.for_user(Repo.get!(Accounts.User, user_id))
    {:ok, release} = Catalogue.get_release(scope, release_id)

    case Splitting.perform(scope, release) do
      {:ok, _count} -> :ok
      {:error, why} -> {:error, why}
    end
  end
end
