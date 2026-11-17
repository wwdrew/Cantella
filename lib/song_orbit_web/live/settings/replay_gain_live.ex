defmodule SongOrbitWeb.Settings.ReplayGainLive do
  @moduledoc """
  ReplayGain settings (#97): whether Releases are measured, and how many
  sets are measured at once.
  """
  use SongOrbitWeb, :live_view

  alias SongOrbit.ReplayGain

  on_mount {SongOrbitWeb.UserAuth, {:require, :manage_settings}}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "ReplayGain") |> load()}
  end

  defp load(socket) do
    assign(socket,
      enabled: ReplayGain.enabled?(),
      soundcheck: ReplayGain.soundcheck?(),
      concurrency: ReplayGain.concurrency(),
      cores: System.schedulers_online(),
      status: ReplayGain.status()
    )
  end

  @impl true
  def handle_event("enabled", %{"on" => on}, socket) do
    :ok = ReplayGain.set_enabled(socket.assigns.current_scope, on == "true")
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("soundcheck", %{"on" => on}, socket) do
    :ok = ReplayGain.set_soundcheck(socket.assigns.current_scope, on == "true")
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("concurrency", %{"n" => n}, socket) do
    n =
      case Integer.parse(n || "") do
        {n, ""} -> n
        _ when n in [nil, ""] -> nil
        _ -> :invalid
      end

    case ReplayGain.set_concurrency(socket.assigns.current_scope, n) do
      :ok -> {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
      _ -> {:noreply, put_flash(socket, :error, "Give a number from 1 to 32.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        ReplayGain
        <:subtitle>
          Each Release's files are measured in the background (ReplayGain 2.0: EBU R128 loudness
          against −18 LUFS, with true peaks), so their volume can be levelled. Measuring only reads
          files; tags change only when you approve it.
        </:subtitle>
      </.header>

      <p id="replaygain-status" class="text-sm">
        {ngettext("1 set of files measured", "%{count} sets of files measured", @status.measured)}
        <span :if={@status.failed > 0} class="text-error">
          · {@status.failed} couldn't be measured
        </span>
        <span :if={@status.queued > 0}>· {@status.queued} Releases waiting</span>
      </p>

      <section id="replaygain-enabled" class="mt-8 space-y-2">
        <label class="flex items-center gap-2 text-sm">
          <input
            type="checkbox"
            id="replaygain-enabled-toggle"
            class="toggle toggle-sm"
            checked={@enabled}
            phx-click="enabled"
            phx-value-on={to_string(!@enabled)}
          /> Measure Releases
        </label>
        <label class="flex items-center gap-2 text-sm">
          <input
            type="checkbox"
            id="replaygain-soundcheck-toggle"
            class="toggle toggle-sm"
            checked={@soundcheck}
            phx-click="soundcheck"
            phx-value-on={to_string(!@soundcheck)}
          /> Write Sound Check to AAC and ALAC
          <span class="text-base-content/60">
            (Apple's own levelling, which Apple players read instead of ReplayGain)
          </span>
        </label>
      </section>

      <section id="replaygain-concurrency" class="mt-8 space-y-2">
        <h2 class="text-lg font-semibold">Measurements at once</h2>
        <.form
          for={%{}}
          id="replaygain-concurrency-form"
          phx-submit="concurrency"
          class="flex items-center gap-2 text-sm"
        >
          <input
            type="number"
            name="n"
            id="replaygain-concurrency-n"
            value={@concurrency}
            min="1"
            max="32"
            class="input input-sm w-20"
          /> at once <span class="text-base-content/60">(this machine has {@cores} cores)</span>
          <button class="btn btn-sm">Save</button>
        </.form>
      </section>
    </Layouts.app>
    """
  end
end
