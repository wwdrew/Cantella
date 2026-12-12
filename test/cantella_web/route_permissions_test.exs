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
end
