defmodule Cantella.SmartViews do
  @moduledoc """
  Smart views: an Albums search and filters saved under a name, so they can
  be reopened in one click. Each belongs to the user who saved it; nobody
  else sees it. A view stores the page's own query parameters, so it keeps
  working as the library changes.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.SmartViews.SmartView

  @doc "The user's saved views, by name."
  def list_smart_views(%Scope{user: user} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok, Repo.all(from v in SmartView, where: v.user_id == ^user.id, order_by: v.name)}
    end
  end

  @doc "Saves a view for the user. `attrs` has a `name` and the page's `params`."
  def create_smart_view(%Scope{user: user} = scope, attrs) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      %SmartView{user_id: user.id}
      |> SmartView.create_changeset(attrs)
      |> Repo.insert()
    end
  end

  @doc "Deletes one of the user's own views. Deleting one that's gone does nothing."
  def delete_smart_view(%Scope{user: user} = scope, id) do
    with :ok <- Authorization.authorize(scope, :view_library),
         {:ok, id} <- Ecto.UUID.cast(id) do
      Repo.delete_all(from v in SmartView, where: v.id == ^id and v.user_id == ^user.id)
      :ok
    else
      :error -> :ok
      {:error, _} = error -> error
    end
  end
end
