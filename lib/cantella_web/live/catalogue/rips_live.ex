defmodule CantellaWeb.Catalogue.RipsLive do
  @moduledoc """
  Files whose audio differs from their rip log (#22, slice 2), and
  Releases whose rip logs show something went wrong (decision 4): read
  errors, Test and Copy disagreeing, or a log edited since. Each links to
  its Release, where the whole Rip summary is.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents
  import CantellaWeb.WorklistComponents

  import CantellaWeb.Recall

  alias Cantella.RipLogs

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: RipLogs.subscribe()
    {:ok, socket |> assign(:page_title, "Rip problems") |> init() |> load(&recall_page/4)}
  end

  @impl true
  def handle_info({:rip_logs, :changed}, socket), do: {:noreply, load(socket)}

  # `fill` is `recall_page/4` as the page opens and `recompute_page/4` after.
  defp load(socket, fill \\ &recompute_page/4),
    do: fill.(socket, :rip_problems, &found/0, &assign/2)

  defp found,
    do: %{
      rows: RipLogs.with_problems(),
      mismatches: RipLogs.mismatches(),
      disagreements: RipLogs.disagreements(),
      unread: RipLogs.unread()
    }

  # Every problem as `%{kind, release, data}`, so each Artist's lists together.
  defp problems(%{rows: rows, mismatches: mism, disagreements: dis, unread: unread}) do
    Enum.map(mism, fn {r, d} -> %{kind: :mismatch, release: r, data: d} end) ++
      Enum.map(dis, fn {r, d} -> %{kind: :disagreement, release: r, data: d} end) ++
      Enum.map(unread, fn {r, d} -> %{kind: :unread, release: r, data: d} end) ++
      Enum.map(rows, fn {r, d} -> %{kind: :log, release: r, data: d} end)
  end

  defp item_id(%{kind: :mismatch, release: r}), do: "mismatch-#{r.id}"
  defp item_id(%{kind: :disagreement, release: r}), do: "disagreement-#{r.id}"
  defp item_id(%{kind: :unread, release: r}), do: "unread-#{r.id}"
  defp item_id(%{kind: :log, release: r}), do: "rips-#{r.id}"

  defp what(:mismatch), do: "Audio differs from its rip log"
  defp what(:disagreement), do: "No one else's rip agrees"
  defp what(:unread), do: "Log can't be read"
  defp what(:log), do: "The log reports a problem"

  defp advice(:mismatch),
    do:
      "These files aren't what their log says came off the disc: bit rot, a bad copy, or an edit since. Rip the disc again, or restore the file from a backup."

  defp advice(:disagreement),
    do:
      "AccurateRip or CTDB knows this disc, but no one else's rip of it matches these files, so even the original rip may have been off. Rip the disc again, ideally in another drive."

  defp advice(:unread),
    do:
      "These .log files aren't an EAC, XLD, whipper or dBpoweramp log Cantella knows, so nothing is checked against them."

  defp advice(:log),
    do:
      "What the log says went wrong when the disc was ripped, or that the log was changed since."

  @impl true
  def handle_async(:recall_page, {:ok, value}, socket),
    do: {:noreply, refreshed_page(socket, value, &assign/2)}

  def handle_async(:recall_page, {:exit, _}, socket), do: {:noreply, socket}

  @impl true
  def render(%{ready?: false} = assigns) do
    ~H"""
    <.loading_page flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]} />
    """
  end

  def render(assigns) do
    assigns = assign(assigns, :artists, assigns |> problems() |> by_artist())

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:rips} />
      <.header eyebrow="Manage" icon="hero-tag">Rip problems</.header>

      <.help_panel
        id="rips-help"
        steps={[
          "Click an artist to open it.",
          "Each item says what's wrong and what to do about it.",
          "Most of these mean ripping the disc again. Cantella can't fix them itself."
        ]}
        note="Nothing here changes your files."
      >
        A rip log is the report your ripping program wrote when you copied a disc. Cantella checks
        it against your files, so it can tell you when a file is damaged, wasn't a clean copy, or
        has a log it doesn't understand.
      </.help_panel>

      <p :if={@artists == []} id="rips-fine" class="text-sm text-muted">
        All done: no rip log shows a problem, and every file checked matches its log.
      </p>

      <div class="space-y-2">
        <.artist_fold
          :for={artist <- @artists}
          id={"rips-artist-#{artist.key}"}
          group={artist}
          open={@open}
        >
          <:summary :let={group}>
            {ngettext("1 problem", "%{count} problems", length(group.rows))}
          </:summary>
          <.item_fold
            :for={row <- artist.rows}
            id={item_id(row)}
            key={item_id(row)}
            folded={@folded}
          >
            <:header>
              <span class="font-medium">{row.release.title}</span>
              <span class="ml-auto text-xs text-warning">{what(row.kind)}</span>
            </:header>
            <p class="mb-2 text-sm text-muted">{advice(row.kind)}</p>
            <.link navigate={~p"/releases/#{row.release.id}"} class="link text-sm">
              Open this release
            </.link>
            <ul :if={row.kind in [:mismatch, :disagreement]} class="mt-2 space-y-0.5">
              <li :for={v <- row.data}>
                <.link
                  navigate={~p"/library/files/#{v.audio_file_id}"}
                  class="font-mono text-xs hover:underline"
                >
                  {v.audio_file.relative_path}
                </.link>
              </li>
            </ul>
            <p
              :for={path <- if(row.kind == :unread, do: row.data, else: [])}
              class="mt-1 font-mono text-xs"
            >
              {path}
            </p>
            <div :for={log <- if(row.kind == :log, do: row.data, else: [])} class="mt-2">
              <p class="font-mono text-xs text-muted">
                <span :if={log.disc_number} class="font-sans">Disc {log.disc_number} ·</span>
                {Path.basename(log.path)}
              </p>
              <ul class="space-y-0.5 text-sm text-warning">
                <li :for={problem <- log.problems}>
                  <.icon name="hero-exclamation-triangle" class="size-4" /> {problem}
                </li>
              </ul>
            </div>
          </.item_fold>
        </.artist_fold>
      </div>
    </Layouts.app>
    """
  end
end
