defmodule CantellaWeb.Admin.UsersLive do
  use CantellaWeb, :live_view

  alias Cantella.Accounts
  alias Cantella.Accounts.User

  on_mount {CantellaWeb.UserAuth, {:require, :manage_users}}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, users} = Accounts.list_users(socket.assigns.current_scope)

    {:ok,
     socket
     |> assign(:page_title, "Users")
     |> assign(:form, to_form(Accounts.change_new_user()))
     |> assign(:new_role, :viewer)
     |> stream(:users, users)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        Users
        <:subtitle>Everyone shares one library. Roles decide who can change it.</:subtitle>
      </.header>

      <div
        id="users"
        phx-update="stream"
        class="divide-y divide-base-300 rounded-lg border border-base-300"
      >
        <div
          :for={{id, user} <- @streams.users}
          id={id}
          class={["flex flex-wrap items-center gap-3 px-4 py-3", user.disabled_at && "opacity-60"]}
        >
          <div class="min-w-32 flex-1 font-medium">
            {user.username}
            <span :if={user.disabled_at} class="ml-2 text-xs text-subtle">disabled</span>
          </div>
          <form id={"role-#{user.id}"} phx-change="set_role">
            <input type="hidden" name="user_id" value={user.id} />
            <select name="role" class="select select-sm" aria-label={"Role for #{user.username}"}>
              {Phoenix.HTML.Form.options_for_select(role_options(), user.role)}
            </select>
          </form>
          <.button
            :if={is_nil(user.disabled_at)}
            id={"disable-#{user.id}"}
            phx-click="disable"
            phx-value-id={user.id}
            data-confirm={"Disable #{user.username}? They'll be logged out everywhere."}
            class="btn btn-sm btn-ghost"
          >
            Disable
          </.button>
          <.button
            :if={user.disabled_at}
            id={"enable-#{user.id}"}
            phx-click="enable"
            phx-value-id={user.id}
            class="btn btn-sm btn-ghost"
          >
            Enable
          </.button>
        </div>
      </div>

      <section class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-3 font-semibold">Add a user</h2>
        <.form
          for={@form}
          id="new-user-form"
          phx-change="validate"
          phx-submit="create"
          class="grid gap-x-3 sm:grid-cols-[1fr_1fr_10rem_auto] sm:items-end"
        >
          <.input field={@form[:username]} label="Username" autocomplete="off" />
          <.input
            field={@form[:password]}
            type="password"
            label="Password"
            autocomplete="new-password"
          />
          <.input
            name="role"
            id="new-user-role"
            type="select"
            label="Role"
            options={role_options()}
            value={@new_role}
          />
          <.button variant="primary" id="create-user" class="btn btn-primary mb-2">Add</.button>
        </.form>
      </section>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("validate", %{"user" => params} = all, socket) do
    form = params |> Accounts.change_new_user() |> Map.put(:action, :validate) |> to_form()
    {:noreply, assign(socket, form: form, new_role: all["role"] || socket.assigns.new_role)}
  end

  def handle_event("create", %{"user" => params, "role" => role}, socket) do
    case Accounts.create_user(socket.assigns.current_scope, params, parse_role(role)) do
      {:ok, user} ->
        {:noreply,
         socket
         |> put_flash(:info, "Added #{user.username}.")
         |> assign(:form, to_form(Accounts.change_new_user()))
         |> stream_insert(:users, user)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("set_role", %{"user_id" => id, "role" => role}, socket) do
    user = Accounts.get_user!(id)

    socket
    |> apply_change(
      Accounts.update_user_role(socket.assigns.current_scope, user, parse_role(role)),
      user
    )
    |> then(&{:noreply, &1})
  end

  def handle_event("disable", %{"id" => id}, socket) do
    user = Accounts.get_user!(id)

    {:noreply,
     apply_change(socket, Accounts.disable_user(socket.assigns.current_scope, user), user)}
  end

  def handle_event("enable", %{"id" => id}, socket) do
    user = Accounts.get_user!(id)

    {:noreply,
     apply_change(socket, Accounts.enable_user(socket.assigns.current_scope, user), user)}
  end

  defp apply_change(socket, {:ok, updated}, _user), do: stream_insert(socket, :users, updated)

  # Re-insert the unchanged User so the form control snaps back to its real value.
  defp apply_change(socket, {:error, reason}, user) do
    socket |> put_flash(:error, error_message(reason)) |> stream_insert(:users, user)
  end

  defp error_message(:last_admin), do: "There must always be at least one enabled Admin."
  defp error_message(:unauthorized), do: "You don't have permission to do that."
  defp error_message(%Ecto.Changeset{}), do: "That change couldn't be saved."

  defp role_options, do: Enum.map(User.roles(), &{String.capitalize(to_string(&1)), &1})

  # Only known roles reach the context; anything else becomes Viewer, the least privileged.
  defp parse_role(role) do
    Enum.find(User.roles(), :viewer, &(to_string(&1) == role))
  end
end
