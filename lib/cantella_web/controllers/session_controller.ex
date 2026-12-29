defmodule CantellaWeb.SessionController do
  use CantellaWeb, :controller

  alias Cantella.Accounts
  alias Cantella.Accounts.LoginThrottle
  alias CantellaWeb.UserAuth

  def new(conn, _params) do
    if Accounts.setup_required?() do
      redirect(conn, to: ~p"/setup")
    else
      render(conn, :new, form: Phoenix.Component.to_form(%{}, as: :user))
    end
  end

  def create(conn, %{"user" => %{"username" => username, "password" => password}}) do
    address = CantellaWeb.ClientAddress.of(conn)

    cond do
      not LoginThrottle.allowed?(username, address) ->
        refuse(conn, username, "Too many wrong passwords. Wait 15 minutes and try again.")

      user = Accounts.get_user_by_username_and_password(username, password) ->
        LoginThrottle.succeeded(username, address)
        UserAuth.log_in_user(conn, user)

      true ->
        LoginThrottle.failed(username, address)
        # Same message for unknown, wrong-password and disabled Users.
        refuse(conn, username, "Invalid username or password.")
    end
  end

  defp refuse(conn, username, message) do
    conn
    |> put_flash(:error, message)
    |> render(:new, form: Phoenix.Component.to_form(%{"username" => username}, as: :user))
  end

  def delete(conn, _params), do: UserAuth.log_out_user(conn)
end
