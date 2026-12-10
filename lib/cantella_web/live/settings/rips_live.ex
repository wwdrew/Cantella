defmodule CantellaWeb.Settings.RipsLive do
  @moduledoc """
  Rip verification settings (#22, slice 3): how often every checked file
  is checked against its rip log again, so bit rot is caught, and how
  many files are checked at once.
  """
  use CantellaWeb, :live_view

  alias Cantella.RipLogs
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :manage_settings}}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Rip verification") |> load()}
  end

  defp load(socket) do
    assign(socket,
      audit_days: RipLogs.audit_days(),
      concurrency: RipLogs.concurrency(),
      cores: System.schedulers_online(),
      status: RipLogs.audit_status(),
      accuraterip: RipLogs.database_on?("accuraterip"),
      ctdb: RipLogs.database_on?("ctdb")
    )
  end

  @impl true
  def handle_event("audit", %{"days" => days}, socket) do
    save(socket, RipLogs.set_audit_days(socket.assigns.current_scope, number(days)), "0 to 365")
  end

  def handle_event("concurrency", %{"n" => n}, socket) do
    save(socket, RipLogs.set_concurrency(socket.assigns.current_scope, number(n)), "1 to 32")
  end

  def handle_event("database", %{"database" => database} = params, socket) do
    on = params["on"] == "true"
    :ok = RipLogs.set_database(socket.assigns.current_scope, database, on)
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("audit-now", _params, socket) do
    :ok = RipLogs.audit_now(socket.assigns.current_scope)

    {:noreply,
     socket |> put_flash(:info, "Checking every file against its rip log again.") |> load()}
  end

  defp number(value) when value in [nil, ""], do: nil

  defp number(value) do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> :invalid
    end
  end

  defp save(socket, :ok, _range), do: {:noreply, socket |> put_flash(:info, "Saved.") |> load()}

  defp save(socket, _error, range),
    do: {:noreply, put_flash(socket, :error, "Give a number from #{range}.")}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        Rip verification
        <:subtitle>
          If a release has a rip log from when you copied the disc, Cantella checks your files
          against it, now and then again on a schedule, to catch files that have quietly gone bad.
        </:subtitle>
      </.header>

      <p id="rips-status" class="text-sm">
        {Map.get(@status.counts, :matches, 0)} match their log,
        <span class={Map.get(@status.counts, :mismatch, 0) > 0 && "font-medium text-error"}>
          {Map.get(@status.counts, :mismatch, 0)} differ from it
        </span>
        and {Map.get(@status.counts, :unverifiable, 0)} can't be checked.
        <span :if={@status.oldest}>The oldest check was {Format.datetime(@status.oldest)}.</span>
        <span :if={@status.queued > 0}>{@status.queued} Releases waiting to be checked.</span>
      </p>

      <section id="rips-audit" class="mt-8 space-y-2">
        <h2 class="text-lg font-semibold">Check again</h2>
        <.form
          for={%{}}
          id="rips-audit-form"
          phx-submit="audit"
          class="flex items-center gap-2 text-sm"
        >
          Every
          <input
            type="number"
            name="days"
            id="rips-audit-days"
            value={@audit_days}
            min="0"
            max="365"
            class="input input-sm w-20"
          /> days <span class="text-muted">(0 never checks again)</span>
          <button class="btn btn-sm">Save</button>
        </.form>
        <button
          id="rips-audit-now"
          phx-click="audit-now"
          data-confirm="Decode and check every file with a rip log again now?"
          class="btn btn-sm btn-ghost"
        >
          Check everything now
        </button>
      </section>

      <section id="rips-databases" class="mt-8 space-y-2">
        <h2 class="text-lg font-semibold">Other people's rips</h2>
        <p class="text-sm text-muted">
          Check against other people's rips of the same pressing.
          <.info>
            Each disc is looked up by its table of contents, never its audio or file names.
          </.info>
        </p>
        <label
          :for={
            {key, name, on} <- [{"accuraterip", "AccurateRip", @accuraterip}, {"ctdb", "CTDB", @ctdb}]
          }
          class="flex items-center gap-2 text-sm"
        >
          <input
            type="checkbox"
            id={"rips-database-#{key}"}
            class="toggle toggle-sm"
            checked={on}
            phx-click="database"
            phx-value-database={key}
            phx-value-on={to_string(!on)}
          /> Ask {name}
        </label>
      </section>

      <section id="rips-concurrency" class="mt-8 space-y-2">
        <h2 class="text-lg font-semibold">Checks at once</h2>
        <.form
          for={%{}}
          id="rips-concurrency-form"
          phx-submit="concurrency"
          class="flex items-center gap-2 text-sm"
        >
          <input
            type="number"
            name="n"
            id="rips-concurrency-n"
            value={@concurrency}
            min="1"
            max="32"
            class="input input-sm w-20"
          /> Releases at once <span class="text-muted">(this machine has {@cores} cores)</span>
          <button class="btn btn-sm">Save</button>
        </.form>
      </section>
    </Layouts.app>
    """
  end
end
