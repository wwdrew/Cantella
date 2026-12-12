defmodule CantellaWeb.SetupController do
  @moduledoc "First-run setup: creates the first Admin. Gone once any User exists."
  use CantellaWeb, :controller

  alias Cantella.Accounts
  alias Cantella.Accounts.SetupToken
  alias CantellaWeb.UserAuth

  plug :only_before_setup

  def new(conn, _params) do
    SetupToken.announce()
    render_form(conn, Accounts.change_new_user(), nil)
  end

  def create(conn, %{"user" => params} = all) do
    if SetupToken.valid?(all["setup_token"]),
      do: create_admin(conn, params),
      else:
        render_form(
          conn,
          Accounts.change_new_user(Map.take(params, ["username"])),
          "That isn't the setup code in the server's log."
        )
  end

  defp render_form(conn, changeset, token_error) do
    render(conn, :new, form: Phoenix.Component.to_form(changeset), token_error: token_error)
  end

  defp create_admin(conn, params) do
    case Accounts.create_first_admin(params) do
      {:ok, user} ->
        conn
        |> put_flash(:info, "Welcome to Cantella. You're the Admin.")
        |> UserAuth.log_in_user(user)

      {:error, %Ecto.Changeset{} = changeset} ->
        render_form(conn, changeset, nil)

      {:error, :already_set_up} ->
        redirect(conn, to: ~p"/login")
    end
  end

  defp only_before_setup(conn, _opts) do
    if Accounts.setup_required?(), do: conn, else: conn |> redirect(to: ~p"/login") |> halt()
  end
end
