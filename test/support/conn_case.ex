defmodule SongOrbitWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use SongOrbitWeb.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint SongOrbitWeb.Endpoint

      use SongOrbitWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import SongOrbitWeb.ConnCase
    end
  end

  setup tags do
    SongOrbit.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  @doc """
  Setup helper that creates a User with the given role (Admin by default) and
  logs them in.

      setup :log_in_admin
  """
  def log_in_admin(context), do: log_in_as(context, :admin)
  def log_in_editor(context), do: log_in_as(context, :editor)
  def log_in_viewer(context), do: log_in_as(context, :viewer)

  defp log_in_as(%{conn: conn}, role) do
    user = SongOrbit.AccountsFixtures.user_fixture(role)
    %{conn: log_in_user(conn, user), user: user, scope: SongOrbit.Accounts.Scope.for_user(user)}
  end

  def log_in_user(conn, user) do
    token = SongOrbit.Accounts.generate_user_session_token(user)

    conn
    |> Phoenix.ConnTest.init_test_session(%{})
    |> Plug.Conn.put_session(:user_token, token)
  end
end
