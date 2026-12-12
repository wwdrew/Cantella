defmodule CantellaWeb.StaleParamsTest do
  @moduledoc "A stale or made-up value doesn't crash a page (#196)."
  use CantellaWeb.ConnCase, async: false

  import Cantella.AccountsFixtures
  import Phoenix.LiveViewTest

  alias CantellaWeb.Params

  setup %{conn: conn} do
    %{conn: log_in_user(conn, user_fixture(:admin))}
  end

  test "only whole numbers are numbers" do
    assert Params.int("42") == 42
    assert Params.int(-1) == -1
    for junk <- ["", "x", "1.5", "4 ", nil, %{}, []], do: assert(Params.int(junk) == nil)
  end

  test "a client or indexer removed elsewhere is reported", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/settings/acquisition")

    for event <- ~w(client-edit client-check client-delete),
        id <- [Ecto.UUID.generate(), "junk"] do
      assert render_click(view, event, %{"id" => id}) =~ "Download Client is already gone"
    end

    for event <- ~w(indexer-edit indexer-delete) do
      assert render_click(view, event, %{"id" => "junk"}) =~ "indexer is already gone"
    end
  end

  test "junk numbers are refused", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/settings/conversion")
    assert render_click(view, "concurrency", %{"n" => "lots"}) =~ "from 1 to 32"
  end

  test "Convert again reaches both of its sections", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/conversions/copies")

    for state <- ~w(audio settings) do
      assert render_click(view, "convert-again", %{"state" => state}) =~
               "nothing to convert again"
    end
  end
end
