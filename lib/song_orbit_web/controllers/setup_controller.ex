defmodule SongOrbitWeb.SetupController do
  @moduledoc "First-run setup: creates the first Admin. Gone once any User exists."
  use SongOrbitWeb, :controller

  alias SongOrbit.Accounts
  alias SongOrbitWeb.UserAuth

  plug :only_before_setup

  def new(conn, _params) do
    render(conn, :new, form: Phoenix.Component.to_form(Accounts.change_new_user()))
  end

  def create(conn, %{"user" => params}) do
    case Accounts.create_first_admin(params) do
      {:ok, user} ->
        conn
        |> put_flash(:info, "Welcome to SongOrbit. You're the Admin.")
        |> UserAuth.log_in_user(user)

      {:error, %Ecto.Changeset{} = changeset} ->
        render(conn, :new, form: Phoenix.Component.to_form(changeset))

      {:error, :already_set_up} ->
        redirect(conn, to: ~p"/login")
    end
  end

  defp only_before_setup(conn, _opts) do
    if Accounts.setup_required?(), do: conn, else: conn |> redirect(to: ~p"/login") |> halt()
  end
end
