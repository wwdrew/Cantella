defmodule CantellaWeb.RipComponents do
  @moduledoc "A Release's rip logs, and its files checked against them, as its page shows them (#22)."
  use CantellaWeb, :html

  alias CantellaWeb.Format

  attr :logs, :list, required: true
  attr :verifications, :map, default: %{}, doc: "verdicts by Audio File ID"
  attr :lookups, :map, default: %{}, doc: "AccurateRip and CTDB answers by lookup key"
  attr :can_edit, :boolean, default: false

  def rip_summary(assigns) do
    ~H"""
    <section id="rip" class="space-y-2">
      <div class="flex flex-wrap items-center gap-2">
        <h2 class="font-semibold">Rip</h2>
        <button
          :if={@can_edit and Enum.any?(@logs, & &1.disc_number)}
          id="rip-verify-now"
          phx-click="rip-verify-now"
          class="btn btn-xs ml-auto"
        >
          Verify now
        </button>
        <button
          :if={@can_edit}
          id="rip-read-again"
          phx-click="rip-read-again"
          class="btn btn-xs btn-ghost"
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
          <span :if={is_nil(log.disc_number)} class="rip-unplaced font-medium text-subtle">
            {log.unplaced}
          </span>
          <span class="font-mono text-xs text-muted">
            {Path.basename(log.path)}<span :if={log.session > 0}> · re-rip {log.session}</span>
          </span>
          <.signature signature={log.signature} />
        </p>
        <p class="mt-1 text-xs text-subtle">
          {log.ripper} {log.version}
          <span :if={log.ripped_at}>· {log.ripped_at}</span>
          <span :if={log.drive}>· {log.drive}</span>
          <span :if={log.read_offset}>· read offset {offset(log.read_offset)}</span>
          <span :if={log.secure == true}>· secure mode</span>
          <span :if={log.secure == false} class="text-warning">· not secure mode</span>
          <span :if={log.range}>· whole disc as one file</span>
        </p>
        <p
          :if={log.disc_number}
          id={"rip-verdicts-#{log.id}"}
          class="rip-verdicts mt-1 text-xs"
        >
          {verdict_summary(log_verdicts(log, @verifications))}
        </p>
        <p
          :if={log.disc_number}
          id={"rip-databases-#{log.id}"}
          class="rip-databases mt-1 text-xs text-subtle"
        >
          {databases_summary(log, @verifications, @lookups)}
        </p>
        <p :for={id <- whole_disc_files(log)} class="rip-image mt-1 text-xs">
          Whole-disc file: <.verdict verification={@verifications[id]} file_id={id} />
        </p>
        <p :if={split_ids(log) != []} class="rip-image mt-1 text-xs">
          Whole disc, now split into {length(split_ids(log))} files, joined:
          <.verdict
            verification={@verifications[hd(split_ids(log))]}
            file_id={hd(split_ids(log))}
          />
        </p>

        <ul :if={log.problems != []} class="rip-problems mt-2 space-y-0.5 text-warning">
          <li :for={problem <- log.problems}>
            <.icon name="hero-exclamation-triangle" class="size-4" /> {problem}
          </li>
        </ul>

        <details :if={log.tracks != []} class="mt-2">
          <summary class="cursor-pointer text-xs text-subtle">
            {ngettext("1 track", "%{count} tracks", length(log.tracks))}
          </summary>
          <table class="table table-xs mt-1">
            <thead>
              <tr>
                <th>Track</th>
                <th>Test and Copy</th>
                <th>AccurateRip, when ripped</th>
                <th>Now</th>
                <th>Other rips</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={track <- log.tracks} data-track={track["number"]}>
                <td class="tabular-nums">{track["number"]}</td>
                <td>{test_and_copy(track)}</td>
                <td>{accuraterip(track["accuraterip"])}</td>
                <td>
                  <.verdict
                    :for={id <- track["audio_file_ids"] || []}
                    verification={@verifications[id]}
                    file_id={id}
                  />
                  <span :if={(track["audio_file_ids"] || []) == []} class="text-muted">
                    No file
                  </span>
                </td>
                <td>
                  <.accuracy
                    :for={id <- track["audio_file_ids"] || []}
                    accuracy={Cantella.RipLogs.accuracy(log, track, @verifications[id], @lookups)}
                  />
                </td>
              </tr>
            </tbody>
          </table>
        </details>
      </div>
    </section>
    """
  end

  attr :verification, :any, required: true
  attr :file_id, :string, required: true

  @doc "One file's verdict against its rip log, linking to the file."
  def verdict(assigns) do
    ~H"""
    <.link
      navigate={~p"/library/files/#{@file_id}"}
      class={["rip-verdict block hover:underline", verdict_class(@verification)]}
      data-verdict={@verification && @verification.verdict}
      title={@verification && "Checked #{Format.datetime(@verification.checked_at)}"}
    >
      {verdict_label(@verification)}
    </.link>
    """
  end

  attr :accuracy, :any, required: true

  @doc "What other people's rips say of one file."
  def accuracy(assigns) do
    ~H"""
    <span
      class={[
        "rip-accuracy block",
        match?(%{verdict: :accurate}, @accuracy) && "text-success",
        match?(%{verdict: :disagrees}, @accuracy) && "font-medium text-error",
        @accuracy in [nil] && "text-muted"
      ]}
      data-accuracy={@accuracy && @accuracy.verdict}
    >
      {accuracy_label(@accuracy)}
    </span>
    """
  end

  @doc "What other people's rips say, in words."
  def accuracy_label(%{verdict: :accurate, accuraterip: ar, ctdb: ctdb} = accuracy) do
    offset = accuracy[:ctdb_offset]

    counts =
      [
        is_integer(ar) && "AccurateRip #{ar}",
        is_integer(ctdb) &&
          if(offset,
            do: "CTDB #{ctdb}, ripped at a drive offset #{abs(offset)} samples different",
            else: "CTDB #{ctdb}"
          )
      ]
      |> Enum.filter(& &1)
      |> Enum.join(", ")

    "Accurate: #{counts}"
  end

  def accuracy_label(%{verdict: :disagrees}), do: "No one else's rip agrees"
  def accuracy_label(%{verdict: :not_found}), do: "Not in the databases"
  def accuracy_label(_), do: "Not looked up yet"

  defp databases_summary(log, verifications, lookups) do
    results =
      for track <- log.tracks, id <- track["audio_file_ids"] || [] do
        Cantella.RipLogs.accuracy(log, track, verifications[id], lookups)
      end

    lookup = lookups[Cantella.RipLogs.lookup_key(log)]

    if lookup do
      [
        database_line("AccurateRip", lookup.accuraterip, results, :accuraterip),
        database_line("CTDB", lookup.ctdb, results, :ctdb)
      ]
      |> Enum.join(" · ")
      |> Kernel.<>(". Looked up #{Format.datetime(lookup.fetched_at)}.")
    else
      "AccurateRip and CTDB: not looked up yet."
    end
  end

  defp database_line(name, %{"status" => "found"}, results, key) do
    found = Enum.map(results, &(&1 && Map.get(&1, key)))
    accurate = Enum.filter(found, &is_integer/1)

    if accurate == [],
      do: "#{name}: knows this pressing, but no track agrees",
      else:
        "#{name}: #{length(accurate)} of #{length(found)} tracks accurate, confidence up to #{Enum.max(accurate)}"
  end

  defp database_line(name, %{"status" => "not_found"}, _results, _key),
    do: "#{name}: doesn't know this pressing"

  defp database_line(name, %{"status" => "off"}, _results, _key), do: "#{name}: switched off"
  defp database_line(name, _answer, _results, _key), do: "#{name}: didn't answer"

  @doc "A verdict in words."
  def verdict_label(nil), do: "Not checked yet"
  def verdict_label(%{verdict: :matches}), do: "Matches its log"
  def verdict_label(%{verdict: :mismatch}), do: "Differs from its log"
  def verdict_label(%{verdict: :unverifiable, reason: reason}), do: "Can't be checked: #{reason}"

  defp verdict_class(%{verdict: :matches}), do: "text-success"
  defp verdict_class(%{verdict: :mismatch}), do: "text-error font-medium"
  defp verdict_class(_), do: "text-muted"

  defp log_verdicts(log, verifications) do
    ids =
      Enum.flat_map(log.tracks, &(&1["audio_file_ids"] || [])) ++
        ((log.image || %{})["audio_file_ids"] || [])

    Enum.map(ids, &verifications[&1])
  end

  defp verdict_summary([]), do: "No files to check."

  defp verdict_summary(verdicts) do
    counts = Enum.frequencies_by(verdicts, &(&1 && &1.verdict))

    [
      counts[:matches] && "#{counts[:matches]} match their log",
      counts[:mismatch] && "#{counts[:mismatch]} differ from it",
      counts[:unverifiable] && "#{counts[:unverifiable]} can't be checked",
      counts[nil] && "#{counts[nil]} not checked yet"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(", ")
    |> Kernel.<>(checked(verdicts))
  end

  defp checked(verdicts) do
    case verdicts |> Enum.reject(&is_nil/1) |> Enum.map(& &1.checked_at) do
      [] -> "."
      dates -> ". Checked #{Format.datetime(Enum.min(dates, DateTime))}."
    end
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

  # A whole-disc rip's one file, or the files it was split into.
  defp whole_disc_files(log) do
    case (log.image || %{})["audio_file_ids"] do
      [id] -> [id]
      _ -> []
    end
  end

  defp split_ids(log) do
    case (log.image || %{})["audio_file_ids"] do
      [_, _ | _] = ids -> ids
      _ -> []
    end
  end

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
