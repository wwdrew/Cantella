defmodule CantellaWeb.RoutePermissionsTest do
  @moduledoc "Every page asks who you are, and pages that change things ask your role (#201)."
  use CantellaWeb.ConnCase, async: false

  import Cantella.AccountsFixtures
  import Phoenix.LiveViewTest

  @public ["/login", "/setup"]

  defp pages do
    for %{verb: :get, path: path} <- CantellaWeb.Router.__routes__(),
        path not in @public,
        not String.starts_with?(path, "/dev"),
        uniq: true do
      path
      |> String.replace(":type", "master")
      |> String.replace(":source", "discogs")
      |> String.replace(~r/:hash/, String.duplicate("a", 64))
      |> String.replace(~r/:[a-z_]+/, Ecto.UUID.generate())
    end
  end

  test "no page is shown to someone not logged in", %{conn: conn} do
    user_fixture(:admin)

    for path <- pages() do
      assert redirected_to(get(conn, path)) == "/login", "#{path} answered without a login"
    end
  end

  test "a Viewer can't open the pages that change things", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(:viewer))

    closed =
      ~w(/admin/users /settings/storage-roots /settings/integrations /settings/conversion
         /settings/rips /settings/backups /settings/replaygain /settings/metadata-rules
         /settings/acquisition /settings/download-rules /metadata/fill /releases/suggestions)

    for path <- closed do
      assert {:error, {kind, _}} = live(conn, path), "#{path} opened for a Viewer"
      assert kind in [:redirect, :live_redirect]
    end

    assert conn |> get("/settings/export") |> Map.fetch!(:status) != 200
  end

  # The page's own words for what it needs, read from its `on_mount`.
  defp live_pages do
    for %{path: path, metadata: %{phoenix_live_view: {view, _action, _opts, _extra}}} <-
          CantellaWeb.Router.__routes__(),
        uniq: true do
      needs =
        for %{id: {CantellaWeb.UserAuth, {:require, action}}} <-
              view.__live__().lifecycle.mount,
            do: action

      {path, view, needs}
    end
  end

  # The home page is for anyone signed in; every other page must say what it needs.
  @for_anyone_signed_in ["/"]

  test "every page says which permission it needs, so a new one can't ship unguarded" do
    for {path, view, needs} <- live_pages(), path not in @for_anyone_signed_in do
      assert [_] = needs,
             "#{inspect(view)} (#{path}) has no `on_mount {CantellaWeb.UserAuth, {:require, action}}`"
    end
  end

  test "each role opens exactly the pages its permissions allow", %{conn: conn} do
    for role <- [:viewer, :editor, :admin] do
      conn = log_in_user(conn, user_fixture(role))

      for {path, _view, [action]} <- live_pages() do
        path = fill(path)
        allowed? = Cantella.Authorization.can?(%Cantella.Accounts.User{role: role}, action)
        denied? = denied?(conn, path)

        assert denied? == not allowed?,
               "#{role} #{if allowed?, do: "was refused", else: "was let into"} #{path} (needs #{action})"
      end
    end
  end

  defp fill(path) do
    path
    |> String.replace(":type", "master")
    |> String.replace(":source", "discogs")
    |> String.replace(~r/:[a-z_]+/, Ecto.UUID.generate())
  end

  # Turned away by the permission check, not by anything else.
  defp denied?(conn, path) do
    case live(conn, path) do
      {:error, {_kind, %{to: "/", flash: flash}}} ->
        flash["error"] == "You don't have permission to do that." or
          Phoenix.Flash.get(flash, :error) == "You don't have permission to do that."

      _ ->
        false
    end
  rescue
    # A page that opens and then can't find the made-up record.
    _ -> false
  end
end
