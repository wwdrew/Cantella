defmodule SongOrbitWeb.SessionController do
  use SongOrbitWeb, :controller

  alias SongOrbit.Accounts
  alias SongOrbitWeb.UserAuth

  def new(conn, _params) do
    if Accounts.setup_required?() do
      redirect(conn, to: ~p"/setup")
    else
      render(conn, :new, form: Phoenix.Component.to_form(%{}, as: :user))
    end
  end

  def create(conn, %{"user" => %{"username" => username, "password" => password}}) do
    if user = Accounts.get_user_by_username_and_password(username, password) do
      UserAuth.log_in_user(conn, user)
    else
      # Same message for unknown, wrong-password and disabled Users.
      conn
      |> put_flash(:error, "Invalid username or password.")
      |> render(:new, form: Phoenix.Component.to_form(%{"username" => username}, as: :user))
    end
  end

  def delete(conn, _params), do: UserAuth.log_out_user(conn)
end
