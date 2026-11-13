defmodule SongOrbitWeb.UserAuth do
  @moduledoc """
  Session handling for controllers (plugs) and LiveViews (`on_mount` hooks).
  Every page requires a logged-in User except login and first-run setup.
  """

  use SongOrbitWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias SongOrbit.{Accounts, Authorization}
  alias SongOrbit.Accounts.Scope

  @session_key :user_token

  ## Logging in and out

  def log_in_user(conn, user) do
    token = Accounts.generate_user_session_token(user)
    return_to = get_session(conn, :user_return_to)

    conn
    |> renew_session()
    |> put_session(@session_key, token)
    |> put_session(:live_socket_id, live_socket_id(token))
    |> redirect(to: return_to || ~p"/")
  end

  def log_out_user(conn) do
    if token = get_session(conn, @session_key), do: Accounts.delete_user_session_token(token)

    if id = get_session(conn, :live_socket_id),
      do: SongOrbitWeb.Endpoint.broadcast(id, "disconnect", %{})

    conn
    |> renew_session()
    |> redirect(to: ~p"/login")
  end

  # Prevents session fixation: drop everything from before login/logout.
  defp renew_session(conn) do
    delete_csrf_token()

    conn
    |> configure_session(renew: true)
    |> clear_session()
  end

  defp live_socket_id(token), do: "users_sessions:#{Base.url_encode64(token)}"

  ## Plugs

  def fetch_current_scope(conn, _opts) do
    user = (token = get_session(conn, @session_key)) && Accounts.get_user_by_session_token(token)
    assign(conn, :current_scope, Scope.for_user(user))
  end

  def require_authenticated_user(conn, _opts) do
    cond do
      conn.assigns.current_scope ->
        conn

      Accounts.setup_required?() ->
        conn |> redirect(to: ~p"/setup") |> halt()

      true ->
        conn
        |> maybe_store_return_to()
        |> put_flash(:error, "Please log in.")
        |> redirect(to: ~p"/login")
        |> halt()
    end
  end

  def redirect_if_user_is_authenticated(conn, _opts) do
    if conn.assigns.current_scope, do: conn |> redirect(to: ~p"/") |> halt(), else: conn
  end

  defp maybe_store_return_to(%{method: "GET"} = conn),
    do: put_session(conn, :user_return_to, current_path(conn))

  defp maybe_store_return_to(conn), do: conn

  ## LiveView hooks

  @doc """
  `on_mount(:require_authenticated, ...)` requires a logged-in User.
  `on_mount({:require, action}, ...)` also requires permission for `action`
  (see `SongOrbit.Authorization`).
  """
  def on_mount(:require_authenticated, _params, session, socket) do
    socket = mount_current_scope(socket, session)

    if socket.assigns.current_scope do
      {:cont, socket}
    else
      {:halt,
       socket
       |> Phoenix.LiveView.put_flash(:error, "Please log in.")
       |> Phoenix.LiveView.redirect(to: ~p"/login")}
    end
  end

  def on_mount({:require, action}, _params, _session, socket) do
    if Authorization.can?(socket.assigns.current_scope, action) do
      {:cont, socket}
    else
      {:halt,
       socket
       |> Phoenix.LiveView.put_flash(:error, "You don't have permission to do that.")
       |> Phoenix.LiveView.redirect(to: ~p"/")}
    end
  end

  defp mount_current_scope(socket, session) do
    Phoenix.Component.assign_new(socket, :current_scope, fn ->
      user = (token = session["user_token"]) && Accounts.get_user_by_session_token(token)
      Scope.for_user(user)
    end)
  end
end
