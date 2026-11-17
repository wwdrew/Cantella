defmodule SongOrbitWeb.RipComponents do
  @moduledoc "A Release's rip logs, as its page shows them (#22, decision 4)."
  use SongOrbitWeb, :html

  attr :logs, :list, required: true
  attr :can_edit, :boolean, default: false

  def rip_summary(assigns) do
    ~H"""
    <section id="rip" class="space-y-2">
      <div class="flex flex-wrap items-center gap-2">
        <h2 class="font-semibold">Rip</h2>
        <button
          :if={@can_edit}
          id="rip-read-again"
          phx-click="rip-read-again"
          class="btn btn-xs btn-ghost ml-auto"
        >
          Read logs again
        </button>
      </div>
      <div
        :for={log <- @logs}
        id={"rip-log-#{log.id}"}
        data-disc={log.disc_number}
        class={[
          "rounded-box border p-3 text-sm",
          if(log.problems != [], do: "border-warning/50 bg-warning/5", else: "border-base-300")
        ]}
      >
        <p class="flex flex-wrap items-baseline gap-x-2 gap-y-1">
          <span :if={log.disc_number} class="font-medium">Disc {log.disc_number}</span>
          <span :if={is_nil(log.disc_number)} class="rip-unplaced font-medium text-base-content/70">
            {log.unplaced}
          </span>
          <span class="font-mono text-xs text-base-content/60">
            {Path.basename(log.path)}<span :if={log.session > 0}> · re-rip {log.session}</span>
          </span>
          <.signature signature={log.signature} />
        </p>
        <p class="mt-1 text-xs text-base-content/70">
          {log.ripper} {log.version}
          <span :if={log.ripped_at}>· {log.ripped_at}</span>
          <span :if={log.drive}>· {log.drive}</span>
          <span :if={log.read_offset}>· read offset {offset(log.read_offset)}</span>
          <span :if={log.secure == true}>· secure mode</span>
          <span :if={log.secure == false} class="text-warning">· not secure mode</span>
          <span :if={log.range}>· whole disc as one file</span>
        </p>

        <ul :if={log.problems != []} class="rip-problems mt-2 space-y-0.5 text-warning">
          <li :for={problem <- log.problems}>
            <.icon name="hero-exclamation-triangle" class="size-4" /> {problem}
          </li>
        </ul>

        <details :if={log.tracks != []} class="mt-2">
          <summary class="cursor-pointer text-xs text-base-content/70">
            {ngettext("1 track", "%{count} tracks", length(log.tracks))}
          </summary>
          <table class="table table-xs mt-1">
            <thead>
              <tr>
                <th>Track</th>
                <th>Test and Copy</th>
                <th>AccurateRip, when ripped</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={track <- log.tracks} data-track={track["number"]}>
                <td class="tabular-nums">{track["number"]}</td>
                <td>{test_and_copy(track)}</td>
                <td>{accuraterip(track["accuraterip"])}</td>
              </tr>
            </tbody>
          </table>
        </details>
      </div>
    </section>
    """
  end

  attr :signature, :atom, required: true

  defp signature(assigns) do
    ~H"""
    <span
      class={[
        "rip-signature badge badge-sm",
        @signature == :signed && "badge-success badge-soft",
        @signature == :edited && "badge-warning",
        @signature == :unsigned && "badge-ghost"
      ]}
      data-signature={@signature}
      title={signature_title(@signature)}
    >
      {signature_label(@signature)}
    </span>
    """
  end

  defp signature_label(:signed), do: "Signed"
  defp signature_label(:edited), do: "Edited"
  defp signature_label(:unsigned), do: "Unsigned"

  defp signature_title(:signed),
    do: "The ripper's signature matches: the log is as it was written."

  defp signature_title(:edited),
    do: "The ripper's signature doesn't match: the log was changed since."

  defp signature_title(:unsigned), do: "The ripper didn't sign this log."

  defp offset(n) when n > 0, do: "+#{n}"
  defp offset(n), do: Integer.to_string(n)

  defp test_and_copy(%{"test_crc" => test, "copy_crc" => copy})
       when is_binary(test) and is_binary(copy),
       do: if(test == copy, do: "Agree (#{copy})", else: "Differ (#{test} / #{copy})")

  defp test_and_copy(%{"copy_crc" => copy}) when is_binary(copy), do: "Copy only (#{copy})"
  defp test_and_copy(_), do: "—"

  defp accuraterip(%{"status" => "accurate", "confidence" => n}) when is_integer(n),
    do: "Accurate, confidence #{n}"

  defp accuraterip(%{"status" => "accurate"}), do: "Accurate"

  defp accuraterip(%{"status" => "inaccurate", "confidence" => n}) when is_integer(n),
    do: "Didn't match, confidence #{n}"

  defp accuraterip(%{"status" => "inaccurate"}), do: "Didn't match"
  defp accuraterip(%{"status" => "not_present"}), do: "Not in the database"
  defp accuraterip(_), do: "Not checked"
end
