defmodule CantellaWeb.Catalogue.RipsLive do
  @moduledoc """
  Files whose audio differs from their rip log (#22, slice 2), and
  Releases whose rip logs show something went wrong (decision 4): read
  errors, Test and Copy disagreeing, or a log edited since. Each links to
  its Release, where the whole Rip summary is.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents

  alias Cantella.RipLogs

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: RipLogs.subscribe()
    {:ok, socket |> assign(:page_title, "Rip problems") |> load()}
  end

  @impl true
  def handle_info({:rip_logs, :changed}, socket), do: {:noreply, load(socket)}

  defp load(socket),
    do:
      assign(socket,
        rows: RipLogs.with_problems(),
        mismatches: RipLogs.mismatches(),
        disagreements: RipLogs.disagreements()
      )

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:rips} />
      <.header>
        Rip problems
        <:hint>
          What these Releases' rip logs say went wrong when they were ripped, or that a log was
          changed since. Nothing's changed in the files.
        </:hint>
      </.header>

      <p
        :if={@rows == [] and @mismatches == [] and @disagreements == []}
        id="rips-fine"
        class="text-sm text-muted"
      >
        No rip log shows a problem, and every file checked matches its log.
      </p>

      <section :if={@mismatches != []} id="rips-mismatches" class="mb-6 space-y-2">
        <h2 class="font-semibold">Audio that differs from its rip log</h2>
        <p class="text-sm text-muted">
          These files aren't what their log says came off the disc: bit rot, a bad copy, or an
          edit since. Rip the disc again, or restore the file from a backup.
        </p>
        <ul class="divide-y divide-base-300 text-sm">
          <li
            :for={{release, verifications} <- @mismatches}
            id={"mismatch-#{release.id}"}
            class="py-2"
          >
            <.link navigate={~p"/releases/#{release.id}"} class="font-medium hover:underline">
              {release.title}
            </.link>
            <span :if={release.artist} class="text-muted">by {release.artist.name}</span>
            <ul class="mt-1 space-y-0.5">
              <li :for={v <- verifications}>
                <.link
                  navigate={~p"/library/files/#{v.audio_file_id}"}
                  class="font-mono text-xs hover:underline"
                >
                  {v.audio_file.relative_path}
                </.link>
              </li>
            </ul>
          </li>
        </ul>
      </section>

      <section :if={@disagreements != []} id="rips-disagreements" class="mb-6 space-y-2">
        <h2 class="font-semibold">No one else's rip agrees</h2>
        <p class="text-sm text-muted">
          AccurateRip or CTDB knows these discs, but no one else's rip of them matches these files,
          so even the original rip may have been off. Rip the disc again, ideally in another drive.
        </p>
        <ul class="divide-y divide-base-300 text-sm">
          <li
            :for={{release, verifications} <- @disagreements}
            id={"disagreement-#{release.id}"}
            class="py-2"
          >
            <.link navigate={~p"/releases/#{release.id}"} class="font-medium hover:underline">
              {release.title}
            </.link>
            <span :if={release.artist} class="text-muted">by {release.artist.name}</span>
            <ul class="mt-1 space-y-0.5">
              <li :for={v <- verifications}>
                <.link
                  navigate={~p"/library/files/#{v.audio_file_id}"}
                  class="font-mono text-xs hover:underline"
                >
                  {v.audio_file.relative_path}
                </.link>
              </li>
            </ul>
          </li>
        </ul>
      </section>

      <h2 :if={@rows != [] and (@mismatches != [] or @disagreements != [])} class="font-semibold">
        Rip problems
      </h2>

      <ul class="divide-y divide-base-300">
        <li :for={{release, logs} <- @rows} id={"rips-#{release.id}"} class="py-3 text-sm">
          <.link navigate={~p"/releases/#{release.id}"} class="font-medium hover:underline">
            {release.title}
          </.link>
          <span :if={release.artist} class="text-muted">by {release.artist.name}</span>
          <div :for={log <- logs} class="mt-1">
            <p class="font-mono text-xs text-muted">
              <span :if={log.disc_number} class="font-sans">Disc {log.disc_number} ·</span>
              {Path.basename(log.path)}
            </p>
            <ul class="space-y-0.5 text-warning">
              <li :for={problem <- log.problems}>
                <.icon name="hero-exclamation-triangle" class="size-4" /> {problem}
              </li>
            </ul>
          </div>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
