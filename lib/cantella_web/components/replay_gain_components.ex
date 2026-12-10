defmodule CantellaWeb.ReplayGainComponents do
  @moduledoc "A Release's ReplayGain: measured beside what its tags say (#97, slice 2)."
  use CantellaWeb, :html

  alias Cantella.ReplayGain
  alias CantellaWeb.Format

  attr :sets, :list, required: true, doc: "`ReplayGain.compared/1`"
  attr :can_edit, :boolean, default: false

  def replaygain(assigns) do
    ~H"""
    <section id="replaygain" class="space-y-2">
      <div class="flex flex-wrap items-center gap-2">
        <h2 class="font-semibold">ReplayGain</h2>
        <button
          :if={@can_edit and Enum.any?(@sets, &(&1.status in [:missing, :outdated]))}
          id="replaygain-write"
          phx-click="replaygain-write"
          class="btn btn-xs btn-primary ml-auto"
        >
          {if Enum.any?(@sets, &(&1.status == :missing)),
            do: "Write ReplayGain",
            else: "Update ReplayGain"}
        </button>
      </div>
      <div
        :for={%{set: set, status: status, files: rows} <- @sets}
        id={"replaygain-set-#{set.id}"}
        data-status={status}
        class={[
          "rounded-box border p-3 text-sm",
          if(status in [:missing, :outdated],
            do: "border-warning/50 bg-warning/5",
            else: "border-base-300"
          )
        ]}
      >
        <p class="flex flex-wrap items-baseline gap-x-2">
          <span class="font-medium">{kind_name(set.kind)}</span>
          <span class="text-muted">in {set.storage_root.name}</span>
          <span class="replaygain-status">{status_text(status)}</span>
        </p>
        <p :if={set.error} class="text-error">Couldn't be measured: {set.error}</p>
        <p :if={set.album_lufs} class="replaygain-album mt-1 text-xs text-subtle">
          Album gain {gain(ReplayGain.gain(set.album_lufs))}, true peak {peak(set.album_peak)}
          <span :if={set.tracks < set.release_tracks} class="text-warning">
            · measured over {set.tracks} of {set.release_tracks} tracks; the rest aren't here
          </span>
          · measured {Format.datetime(set.measured_at)}
        </p>
        <details :if={rows != []} class="mt-2">
          <summary class="cursor-pointer text-xs text-subtle">
            {ngettext("1 track", "%{count} tracks", length(rows))}
          </summary>
          <table class="table table-xs mt-1">
            <thead>
              <tr>
                <th>File</th>
                <th>Measured</th>
                <th>Its tags</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- rows} data-file={row.file.id}>
                <td class="font-mono">{Path.basename(row.file.relative_path)}</td>
                <td>
                  {gain(ReplayGain.gain(row.measured["lufs"]))}, peak {peak(row.measured["peak"])}
                </td>
                <td class="replaygain-tags">{tags_text(row.tags)}</td>
              </tr>
            </tbody>
          </table>
        </details>
      </div>
    </section>
    """
  end

  defp kind_name("flac" <> _), do: "FLAC"
  defp kind_name("mp3" <> _), do: "MP3"
  defp kind_name("m4a/alac"), do: "ALAC"
  defp kind_name("m4a/" <> _), do: "AAC"
  defp kind_name("opus" <> _), do: "Opus"
  defp kind_name("ogg" <> _), do: "Ogg Vorbis"
  defp kind_name(kind), do: kind

  @doc "A status in words."
  def status_text(:missing), do: "No ReplayGain, or only some of it"
  def status_text(:outdated), do: "ReplayGain is out of date"
  def status_text(:current), do: "ReplayGain is up to date"
  def status_text(_), do: "Not measured yet"

  defp tags_text(%{track_gain: nil}), do: "None"

  defp tags_text(tags) do
    album = if tags.album_gain, do: ", album #{gain(tags.album_gain)}", else: ", no album gain"
    old = if tags.version == 1, do: " (ReplayGain 1)", else: ""
    "#{gain(tags.track_gain)}#{album}#{old}"
  end

  defp gain(db), do: :erlang.float_to_binary(db * 1.0, decimals: 2) <> " dB"
  defp peak(nil), do: "—"
  defp peak(p), do: :erlang.float_to_binary(p * 1.0, decimals: 3)
end
