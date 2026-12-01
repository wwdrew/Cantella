defmodule Cantella.SmartViewsTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures

  alias Cantella.SmartViews

  test "saves a view and lists it for its owner, by name" do
    scope = scope_fixture(:viewer)

    {:ok, _} =
      SmartViews.create_smart_view(scope, %{name: "Lossy", params: %{"family" => "lossy"}})

    {:ok, _} = SmartViews.create_smart_view(scope, %{name: "Ana", params: %{"q" => "ana"}})

    assert {:ok, [%{name: "Ana"}, %{name: "Lossy", params: %{"family" => "lossy"}}]} =
             SmartViews.list_smart_views(scope)
  end

  test "views are private to the user who saved them" do
    mine = scope_fixture(:viewer)
    theirs = scope_fixture(:viewer)

    {:ok, view} = SmartViews.create_smart_view(mine, %{name: "Mine", params: %{"q" => "x"}})

    assert {:ok, []} = SmartViews.list_smart_views(theirs)

    # Deleting someone else's view does nothing.
    assert :ok = SmartViews.delete_smart_view(theirs, view.id)
    assert {:ok, [_]} = SmartViews.list_smart_views(mine)

    assert :ok = SmartViews.delete_smart_view(mine, view.id)
    assert {:ok, []} = SmartViews.list_smart_views(mine)
  end

  test "keeps only the Albums page's own parameters" do
    scope = scope_fixture(:viewer)

    {:ok, view} =
      SmartViews.create_smart_view(scope, %{
        name: "Filtered",
        params: %{"family" => "lossless", "evil" => "x", "q" => ""}
      })

    assert view.params == %{"family" => "lossless"}
  end

  test "needs a name, something to save, and a name not already used" do
    scope = scope_fixture(:viewer)

    assert {:error, changeset} =
             SmartViews.create_smart_view(scope, %{name: " ", params: %{"q" => "a"}})

    assert %{name: ["can't be blank"]} = errors_on(changeset)

    assert {:error, changeset} =
             SmartViews.create_smart_view(scope, %{name: "Empty", params: %{}})

    assert %{params: [_]} = errors_on(changeset)

    {:ok, _} = SmartViews.create_smart_view(scope, %{name: "Same", params: %{"q" => "a"}})

    assert {:error, changeset} =
             SmartViews.create_smart_view(scope, %{name: "Same", params: %{"q" => "b"}})

    assert %{name: ["is already used"]} = errors_on(changeset)
  end

  test "deleting with an id that isn't one does nothing" do
    assert :ok = SmartViews.delete_smart_view(scope_fixture(:viewer), "not-an-id")
  end
end
