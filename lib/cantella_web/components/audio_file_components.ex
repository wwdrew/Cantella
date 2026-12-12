defmodule CantellaWeb.AudioFileComponents do
  @moduledoc """
  One Audio File's detail body: identity, rip, copies, links, technical
  facts, snapshots, values, tags, history, and pictures — shared by the
  file page and an expanded Track on a Release.
  """
  use CantellaWeb, :html

  alias Cantella.Library.FileType
  alias CantellaWeb.Format

  import CantellaWeb.ProvenanceComponents

  attr :id_prefix, :string, default: "", doc: "prefix for nested section ids"
  attr :file, :map, required: true
  attr :facts, :map, required: true
  attr :baseline, :any, default: nil
  attr :versions, :list, default: []
  attr :value_rows, :list, default: []
  attr :can_edit, :boolean, default: false
  attr :embedded?, :boolean, default: false, doc: "compact panel inside a tracklist row"

  @doc "The file page's sections (without page chrome / alerts)."
  def file_detail(assigns) do
    assigns =
      assign(assigns,
        rip_summary: rip_summary(assigns.facts.rip, assigns.file),
        copies_summary: copies_summary(assigns.facts, assigns.facts.copy_of),
        elsewhere_summary: elsewhere_summary(assigns.facts),
        technical_summary: technical_summary(assigns.file),
        snapshot_summary:
          if(assigns.baseline,
            do: "Baseline " <> Format.datetime(assigns.baseline.inserted_at),
            else: "None"
          ),
        history_summary: ngettext("1 event", "%{count} events", length(assigns.versions)),
        track: assigns.facts.track,
        rip: assigns.facts.rip,
        rip_accuracy: assigns.facts.rip_accuracy,
        copy_of: assigns.facts.copy_of,
        section_class:
          if(assigns.embedded?,
            do: "px-1 py-3 first:pt-0 last:pb-0",
            else: "rounded-lg border border-base-300 p-4"
          ),
        heading_class:
          if(assigns.embedded?,
            do: "mb-2 text-xs font-semibold uppercase tracking-wider text-faint",
            else: "mb-3 font-semibold"
          )
      )

    ~H"""
    <div class={[
      @embedded? &&
        "divide-y divide-base-300/50",
      !@embedded? && "contents"
    ]}>
      <div
        :if={@embedded?}
        class="flex flex-wrap items-center justify-between gap-x-3 gap-y-1 py-2.5 text-xs"
      >
        <p class="min-w-0 truncate font-mono text-muted" title={@file.relative_path}>
          <span :if={@file.storage_root} class="text-faint">{@file.storage_root.name}/</span>{Path.basename(
            @file.relative_path
          )}
        </p>
        <.link
          navigate={~p"/library/files/#{@file.id}"}
          class="shrink-0 font-medium text-primary hover:underline"
        >
          Open file
        </.link>
      </div>

      <ul
        :if={@facts.attention != []}
        id={"#{@id_prefix}file-attention"}
        class={[
          "alert alert-error flex-col items-start gap-1 text-sm",
          @embedded? && "my-2 rounded-lg py-2"
        ]}
      >
        <li :for={{text, path} <- @facts.attention}>
          <.icon name="hero-exclamation-circle" class="size-4" /> {text}
          <.link navigate={path} class="link">Sort it out</.link>
        </li>
      </ul>

      <.file_tabs
        embedded?={@embedded?}
        facts={@facts}
        file={@file}
        id_prefix={@id_prefix}
        section_class={@section_class}
      />

      <.file_facts
        embedded?={@embedded?}
        facts={@facts}
        id_prefix={@id_prefix}
        rip={@rip}
        rip_accuracy={@rip_accuracy}
        rip_summary={@rip_summary}
        technical_summary={@technical_summary}
      />

      <.file_more
        baseline={@baseline}
        can_edit={@can_edit}
        copies_summary={@copies_summary}
        copy_of={@copy_of}
        elsewhere_summary={@elsewhere_summary}
        embedded?={@embedded?}
        facts={@facts}
        file={@file}
        heading_class={@heading_class}
        history_summary={@history_summary}
        id_prefix={@id_prefix}
        rip={@rip}
        rip_accuracy={@rip_accuracy}
        rip_summary={@rip_summary}
        section_class={@section_class}
        snapshot_summary={@snapshot_summary}
        technical_summary={@technical_summary}
        track={@track}
        value_rows={@value_rows}
        versions={@versions}
      />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :embedded?, :boolean, default: false
  slot :inner_block, required: true

  # Inside a tracklist row everything past the key facts is one fold.
  defp more(%{embedded?: true} = assigns) do
    ~H"""
    <details id={@id} class="group">
      <summary class="flex cursor-pointer list-none items-center gap-1.5 py-2 text-xs text-muted hover:text-base-content [&::-webkit-details-marker]:hidden">
        <.icon
          name="hero-chevron-right-mini"
          class="size-4 transition-transform group-open:rotate-90"
        /> More details
      </summary>
      <div class="divide-y divide-base-300/50">{render_slot(@inner_block)}</div>
    </details>
    """
  end

  defp more(assigns), do: ~H"{render_slot(@inner_block)}"

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :summary, :string, default: nil, doc: "what it says, one line, when folded"
  attr :open, :boolean, default: false
  attr :embedded?, :boolean, default: false
  attr :section_class, :string, default: nil
  attr :heading_class, :string, default: nil
  slot :extra, doc: "beside the title"
  slot :inner_block, required: true

  # A section of the detail: a heading on the file page; inside a tracklist
  # row, a fold that says what's in it, so the row reads as a short list.
  defp block(%{embedded?: true} = assigns) do
    ~H"""
    <details id={@id} open={@open} class="group py-0.5">
      <summary class="flex cursor-pointer list-none items-center gap-2 py-2 [&::-webkit-details-marker]:hidden">
        <.icon
          name="hero-chevron-right-mini"
          class="size-4 shrink-0 text-faint transition-transform group-open:rotate-90"
        />
        <h2 class="shrink-0 text-xs font-semibold uppercase tracking-wider text-subtle">
          {@title}
          <span :for={extra <- @extra} class="ml-1 font-normal normal-case tracking-normal text-muted">
            {render_slot(extra)}
          </span>
        </h2>
        <span
          :if={@summary}
          class="ml-auto min-w-0 truncate text-xs text-muted group-open:hidden"
        >
          {@summary}
        </span>
      </summary>
      <div class="pb-2 pl-6">{render_slot(@inner_block)}</div>
    </details>
    """
  end

  defp block(assigns) do
    ~H"""
    <section id={@id} class={@section_class}>
      <h2 class={@heading_class}>
        {@title}
        <span :for={extra <- @extra} class="ml-1 font-normal normal-case tracking-normal text-muted">
          {render_slot(extra)}
        </span>
      </h2>
      {render_slot(@inner_block)}
    </section>
    """
  end

  defp tags_summary(%{tags: tags}) when map_size(tags) == 0, do: "None"
  defp tags_summary(%{tags: tags}), do: ngettext("1 tag", "%{count} tags", map_size(tags))

  attr :label, :string, required: true
  slot :inner_block, required: true

  defp fact(assigns) do
    ~H"""
    <div class="min-w-0">
      <dt class="text-xs text-muted">{@label}</dt>
      <dd class="truncate tabular-nums">{render_slot(@inner_block) || "—"}</dd>
    </div>
    """
  end

  defp rip_summary(nil, file),
    do:
      if(FileType.lossless?(file.format, file.codec),
        do: "No rip log",
        else: "Lossy, not checked"
      )

  defp rip_summary(rip, _file), do: CantellaWeb.RipComponents.verdict_label(rip)

  defp copies_summary(%{copies: copies}, copy_of) do
    cond do
      copy_of && copies == [] -> "A Copy"
      copies == [] -> "None"
      true -> ngettext("1 Copy", "%{count} Copies", length(copies))
    end
  end

  defp elsewhere_summary(facts) do
    case Enum.reject(
           [facts.musicbrainz && "MusicBrainz", facts.discogs && "Discogs"],
           &(&1 in [nil, false])
         ) do
      [] -> "Not linked"
      names -> Enum.join(names, " · ")
    end
  end

  defp technical_summary(file) do
    [
      format(file),
      file.sample_rate && "#{file.sample_rate / 1000} kHz",
      file.bit_depth && "#{file.bit_depth}-bit",
      file.size && Format.size(file.size)
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp acoustid_text(nil), do: "Not fingerprinted yet"

  defp acoustid_text(%{error: error}) when is_binary(error),
    do: "Couldn't be fingerprinted: #{error}"

  defp acoustid_text(%{looked_up_at: nil}), do: "Fingerprinted; not looked up yet"

  defp acoustid_text(%{outcome: :identified, score: score}),
    do: "Identified (score #{Float.round(score * 100) |> trunc()}%)"

  defp acoustid_text(%{outcome: :doubtful, score: score}) when is_float(score),
    do: "Not sure (best score #{Float.round(score * 100) |> trunc()}%)"

  defp acoustid_text(%{outcome: :doubtful}), do: "Not sure"
  defp acoustid_text(%{outcome: :unknown}), do: "Not known to AcoustID"
  defp acoustid_text(_), do: "Fingerprinted"

  defp comparison(nil, _now), do: "—"
  defp comparison(same, same), do: "#{same} ✓"
  defp comparison(expected, now), do: "#{expected} ≠ #{now}"

  defp copy_state(:tags), do: "Out of date: its original's tags or cover changed since."
  defp copy_state(:audio), do: "Out of date: its original's audio changed since."
  defp copy_state(:settings), do: "Made with quality settings that have changed since."

  defp copy_state(:original_gone),
    do: "Its original is missing or deleted, so it's left exactly as it is."

  defp copy_state(:current), do: "Up to date."
  defp copy_state(_), do: ""

  defp format(%{codec: nil} = file), do: file.format |> to_string() |> String.upcase()
  defp format(file), do: "#{file.format |> to_string() |> String.upcase()} (#{file.codec})"

  defp channels(nil), do: nil
  defp channels(1), do: "Mono"
  defp channels(2), do: "Stereo"
  defp channels(n), do: "#{n} channels"

  defp track_position(%{track_number: nil}), do: "A track"
  defp track_position(%{disc_number: 1, track_number: n}), do: "Track #{n}"
  defp track_position(%{disc_number: d, track_number: n}), do: "Disc #{d}, track #{n}"

  defp version_icon(:first_seen), do: "hero-sparkles"
  defp version_icon(:moved), do: "hero-arrow-right-circle"
  defp version_icon(:tags_changed), do: "hero-tag"
  defp version_icon(:audio_changed), do: "hero-arrows-right-left"
  defp version_icon(:audio_reviewed), do: "hero-check-circle"
  defp version_icon(:missing), do: "hero-question-mark-circle"
  defp version_icon(:found), do: "hero-magnifying-glass-circle"
  defp version_icon(:tags_written), do: "hero-pencil-square"
  defp version_icon(:renamed), do: "hero-folder-arrow-down"

  defp version_text(%{kind: :first_seen}), do: "First read. Baseline Tag Snapshot taken."
  defp version_text(%{kind: :moved} = v), do: "Moved from #{v.details["from"]}"
  defp version_text(%{kind: :tags_changed}), do: "Tags changed outside Cantella"
  defp version_text(%{kind: :audio_changed}), do: "Audio changed. Needs review."

  defp version_text(%{kind: :audio_reviewed} = v),
    do: "Audio change accepted by #{v.details["by"]}"

  defp version_text(%{kind: :missing, details: %{"reason" => "storage_root_removed"}}),
    do: "Its Storage Root was removed. History kept."

  defp version_text(%{kind: :missing}), do: "A Scan couldn't find it"
  defp version_text(%{kind: :found}), do: "Found again"
  defp version_text(%{kind: :tags_written}), do: "Tags written by Cantella"
  defp version_text(%{kind: :renamed} = v), do: "Renamed by Cantella from #{v.details["from"]}"

  defp short_hash(hash), do: hash |> Base.encode16(case: :lower) |> binary_part(0, 16)

  # Collection rows that say the same, together, in the order first seen.
  defp collection_groups(rows) do
    rows
    |> Enum.map(&{Cantella.Discogs.Collection.status_label(&1.item, &1.status), &1})
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort_by(fn {label, _} ->
      Enum.find_index(
        rows,
        &(Cantella.Discogs.Collection.status_label(&1.item, &1.status) == label)
      )
    end)
  end

  # One Discogs item as an edition: its formats and year, else its title.
  defp collection_edition(item) do
    [item.formats || Enum.join(Cantella.Discogs.Collection.media(item), ", "), item.year]
    |> Enum.reject(&(&1 in [nil, "", 0]))
    |> Enum.join(" · ")
    |> case do
      "" -> item.title || "Discogs release #{item.discogs_release_id}"
      text -> text
    end
  end

  defp file_more(assigns) do
    ~H"""
    <.more embedded?={@embedded?} id={"#{@id_prefix}more"}>
      <.file_identity
        embedded?={@embedded?}
        facts={@facts}
        heading_class={@heading_class}
        id_prefix={@id_prefix}
        section_class={@section_class}
        track={@track}
      />

      <.file_rip
        embedded?={@embedded?}
        file={@file}
        heading_class={@heading_class}
        id_prefix={@id_prefix}
        rip={@rip}
        rip_accuracy={@rip_accuracy}
        rip_summary={@rip_summary}
        section_class={@section_class}
      />

      <.file_copies
        copies_summary={@copies_summary}
        copy_of={@copy_of}
        embedded?={@embedded?}
        facts={@facts}
        heading_class={@heading_class}
        id_prefix={@id_prefix}
        section_class={@section_class}
      />

      <.file_web
        elsewhere_summary={@elsewhere_summary}
        embedded?={@embedded?}
        facts={@facts}
        heading_class={@heading_class}
        id_prefix={@id_prefix}
        section_class={@section_class}
        track={@track}
      />

      <.file_technical
        embedded?={@embedded?}
        file={@file}
        heading_class={@heading_class}
        id_prefix={@id_prefix}
        section_class={@section_class}
        technical_summary={@technical_summary}
      />

      <.file_snapshots
        baseline={@baseline}
        embedded?={@embedded?}
        file={@file}
        heading_class={@heading_class}
        id_prefix={@id_prefix}
        section_class={@section_class}
        snapshot_summary={@snapshot_summary}
      />

      <.file_values
        can_edit={@can_edit}
        embedded?={@embedded?}
        file={@file}
        heading_class={@heading_class}
        id_prefix={@id_prefix}
        section_class={@section_class}
        track={@track}
        value_rows={@value_rows}
      />

      <.file_tags
        embedded?={@embedded?}
        file={@file}
        heading_class={@heading_class}
        id_prefix={@id_prefix}
        section_class={@section_class}
      />

      <.file_history
        embedded?={@embedded?}
        heading_class={@heading_class}
        history_summary={@history_summary}
        id_prefix={@id_prefix}
        section_class={@section_class}
        versions={@versions}
      />

      <.file_pictures
        embedded?={@embedded?}
        file={@file}
        heading_class={@heading_class}
        id_prefix={@id_prefix}
        section_class={@section_class}
      />
    </.more>
    """
  end

  defp file_facts(assigns) do
    ~H"""
    <dl
      :if={@embedded?}
      id={"#{@id_prefix}track-summary"}
      class="grid grid-cols-[5.5rem_minmax(0,1fr)] gap-x-4 gap-y-2 py-3 text-sm"
    >
      <dt :if={@facts.recording} class="text-muted">Recording</dt>
      <dd :if={@facts.recording} id={"#{@id_prefix}identity-recording"} class="min-w-0 truncate">
        {@facts.recording.title}
        <a
          :if={@facts.recording.musicbrainz_id}
          href={"https://musicbrainz.org/recording/#{@facts.recording.musicbrainz_id}"}
          target="_blank"
          rel="noopener"
          class="link text-muted"
        >
          MusicBrainz
        </a>
      </dd>
      <dt class="text-muted">AcoustID</dt>
      <dd
        id={"#{@id_prefix}identity-acoustid"}
        data-outcome={@facts.fingerprint && @facts.fingerprint.outcome}
      >
        {acoustid_text(@facts.fingerprint)}
        <span :if={@facts.acoustid == :agrees} class="text-success">· matches the catalogue</span>
        <span :if={@facts.acoustid == :disagrees} class="font-medium text-error">
          · not the catalogue's Recording
        </span>
      </dd>
      <dt :if={@facts.isrc} class="text-muted">ISRC</dt>
      <dd :if={@facts.isrc} id={"#{@id_prefix}identity-isrc"} class="font-mono text-xs">
        {@facts.isrc}
      </dd>
      <dt class="text-muted">Rip</dt>
      <dd :if={@rip} id={"#{@id_prefix}file-rip"} data-verdict={@rip.verdict}>
        <span class={[@rip.verdict == :mismatch && "font-medium text-error"]}>
          {CantellaWeb.RipComponents.verdict_label(@rip)}
        </span>
        <span :if={@rip.verdict == :mismatch} class="text-error">
          · its audio has changed since it was ripped
        </span>
        <span
          :if={@rip_accuracy}
          id={"#{@id_prefix}file-rip-accuracy"}
          data-accuracy={@rip_accuracy.verdict}
          class="text-muted"
        >
          · {CantellaWeb.RipComponents.accuracy_label(@rip_accuracy)}
        </span>
      </dd>
      <dd :if={!@rip} id={"#{@id_prefix}file-no-rip"} class="text-muted">{@rip_summary}</dd>
      <dt class="text-muted">Quality</dt>
      <dd>{@technical_summary}</dd>
    </dl>
    """
  end

  defp file_tabs(assigns) do
    ~H"""
    <nav
      :if={@facts.other_files != []}
      id={"#{@id_prefix}file-switcher"}
      class={["flex flex-wrap items-center gap-2 text-sm", @embedded? && @section_class]}
      aria-label="This Track's files"
    >
      <span class="text-muted">This Track's files:</span>
      <span class="badge badge-sm badge-primary">
        {Format.file_type(FileType.of(@file))} · this one
      </span>
      <.link
        :for={other <- @facts.other_files}
        navigate={~p"/library/files/#{other.id}"}
        class="badge badge-sm badge-ghost hover:underline"
        title={"#{other.storage_root.name}: #{other.relative_path}"}
      >
        {Format.file_type(FileType.of(other))}
      </.link>
    </nav>
    """
  end

  defp file_identity(assigns) do
    ~H"""
    <.block
      :if={!@embedded?}
      id={"#{@id_prefix}identity"}
      title="Identity"
      embedded?={@embedded?}
      section_class={@section_class}
      heading_class={@heading_class}
      summary={acoustid_text(@facts.fingerprint)}
      open
    >
      <dl class="grid grid-cols-1 gap-x-6 gap-y-2 text-sm sm:grid-cols-2">
        <.fact :if={!@embedded?} label="Track">
          <span :if={@track} id={"#{@id_prefix}identity-track"}>
            {track_position(@track)}, {@track.title}, on
            <.link navigate={~p"/releases/#{@track.release.id}"} class="link">
              {@track.release.title}
            </.link>
            <span :if={@track.release.artist}>
              by
              <.link navigate={~p"/artists/#{@track.release.artist.id}"} class="link">
                {@track.release.artist.name}
              </.link>
            </span>
          </span>
          <span :if={!@track} class="text-muted">Not catalogued yet</span>
        </.fact>
        <.fact label="Recording">
          <span :if={@facts.recording} id={"#{@id_prefix}identity-recording"}>
            {@facts.recording.title}
            <a
              :if={@facts.recording.musicbrainz_id}
              href={"https://musicbrainz.org/recording/#{@facts.recording.musicbrainz_id}"}
              target="_blank"
              rel="noopener"
              class="link"
            >
              on MusicBrainz
            </a>
          </span>
        </.fact>
        <.fact label="AcoustID">
          <span
            id={"#{@id_prefix}identity-acoustid"}
            data-outcome={@facts.fingerprint && @facts.fingerprint.outcome}
          >
            {acoustid_text(@facts.fingerprint)}
            <a
              :if={@facts.fingerprint && @facts.fingerprint.acoustid_id}
              href={"https://acoustid.org/track/#{@facts.fingerprint.acoustid_id}"}
              target="_blank"
              rel="noopener"
              class="link"
            >
              on AcoustID
            </a>
            <span :if={@facts.acoustid == :agrees} class="text-success">
              · the catalogue's Recording
            </span>
            <span :if={@facts.acoustid == :disagrees} class="font-medium text-error">
              · not the catalogue's Recording
            </span>
          </span>
        </.fact>
        <.fact label="ISRC">
          <span id={"#{@id_prefix}identity-isrc"}>{@facts.isrc}</span>
        </.fact>
      </dl>
    </.block>
    """
  end

  defp file_rip(assigns) do
    ~H"""
    <.block
      :if={!@embedded?}
      id={"#{@id_prefix}rip-section"}
      title="Rip"
      embedded?={@embedded?}
      section_class={@section_class}
      heading_class={@heading_class}
      summary={@rip_summary}
      open
    >
      <p
        :if={@rip}
        id={"#{@id_prefix}file-rip"}
        data-verdict={@rip.verdict}
        class={["text-sm", @rip.verdict == :mismatch && "text-error"]}
      >
        <.icon name="hero-check-badge" class="size-4 align-text-bottom" />
        {CantellaWeb.RipComponents.verdict_label(@rip)}<span :if={@rip.rip_log}>
          ({@rip.rip_log.ripper}, {Path.basename(@rip.rip_log.path)})</span>.
        Checked {Format.datetime(@rip.checked_at)}.
        <span :if={@rip.verdict == :mismatch}>
          Its audio has changed since it was ripped: bit rot, a bad copy, or an edit.
        </span>
        <span
          :if={@rip_accuracy}
          id={"#{@id_prefix}file-rip-accuracy"}
          data-accuracy={@rip_accuracy.verdict}
        >
          Other rips: {CantellaWeb.RipComponents.accuracy_label(@rip_accuracy)}.
        </span>
      </p>
      <p :if={!@rip} id={"#{@id_prefix}file-no-rip"} class="text-sm text-muted">
        {if FileType.lossless?(@file.format, @file.codec),
          do: "No rip log describes this file.",
          else: "A lossy file can't be checked against a rip log."}
      </p>
      <table :if={@rip && @rip.comparisons != []} class="table table-xs mt-2">
        <thead>
          <tr>
            <th>Log</th>
            <th>CRC32</th>
            <th>AccurateRip v1</th>
            <th>AccurateRip v2</th>
          </tr>
        </thead>
        <tbody>
          <tr
            :for={c <- @rip.comparisons}
            class="rip-comparison"
            data-matches={to_string(c["matches"])}
          >
            <td class="font-mono">{Path.basename(c["path"])}</td>
            <td :for={key <- ~w(crc ar_v1 ar_v2)} class="font-mono">
              {comparison(c["expected"][key], @rip.computed[key])}
            </td>
          </tr>
        </tbody>
      </table>
    </.block>
    """
  end

  defp file_copies(assigns) do
    ~H"""
    <.block
      :if={@copy_of || @facts.copies != []}
      id={"#{@id_prefix}copies-section"}
      title="Copies"
      embedded?={@embedded?}
      section_class={@section_class}
      heading_class={@heading_class}
      summary={@copies_summary}
    >
      <div :if={@copy_of} id={"#{@id_prefix}file-copy-of"} class="text-sm">
        <.icon name="hero-arrow-path-rounded-square" class="size-4 align-text-bottom" />
        A Copy Cantella {if @copy_of.record.action == :copy,
          do: "copied",
          else: "converted to #{Cantella.Conversion.format_name(@copy_of.record.conversion.format)}"}
        <span :if={@copy_of.record.done_at}>on {Format.datetime(@copy_of.record.done_at)}</span>
        <span :if={@copy_of.original && is_nil(@copy_of.original.missing_since)}>
          from <.link navigate={~p"/library/files/#{@copy_of.original.id}"} class="link">
            {@copy_of.original.relative_path}
          </.link>.
        </span>
        <span id={"#{@id_prefix}file-copy-state"} data-state={@copy_of.state}>
          {copy_state(@copy_of.state)}
        </span>
        <.link
          :if={@copy_of.state in [:tags, :audio, :settings]}
          navigate={~p"/conversions/copies"}
          class="link"
        >
          See Copies
        </.link>
      </div>
      <ul :if={@facts.copies != []} id={"#{@id_prefix}file-copies"} class="space-y-1 text-sm">
        <li :for={copy <- @facts.copies} data-state={copy.state}>
          <.link navigate={~p"/library/files/#{copy.copy.id}"} class="link font-mono text-xs">
            {copy.copy.storage_root.name}: {copy.copy.relative_path}
          </.link>
          <span class="text-muted">· {copy_state(copy.state)}</span>
        </li>
      </ul>
    </.block>
    """
  end

  defp file_web(assigns) do
    ~H"""
    <.block
      :if={@track}
      id={"#{@id_prefix}web-databases"}
      title="Its Release elsewhere"
      embedded?={@embedded?}
      section_class={@section_class}
      heading_class={@heading_class}
      summary={@elsewhere_summary}
    >
      <ul class="flex flex-col gap-1 text-sm sm:flex-row sm:flex-wrap sm:gap-x-4 sm:gap-y-1">
        <li id={"#{@id_prefix}web-musicbrainz"}>
          <span class="text-muted">MusicBrainz</span>
          <a
            :if={@facts.musicbrainz}
            href={Cantella.MusicBrainz.url(@facts.musicbrainz)}
            target="_blank"
            rel="noopener"
            class="link"
          >
            {@facts.musicbrainz.name || "linked"}
          </a>
          <span :if={!@facts.musicbrainz} class="text-faint">not linked</span>
        </li>
        <li id={"#{@id_prefix}web-discogs"}>
          <span class="text-muted">Discogs</span>
          <a
            :if={@facts.discogs}
            href={Cantella.Discogs.url(@facts.discogs)}
            target="_blank"
            rel="noopener"
            class="link"
          >
            {@facts.discogs.name || "linked"}
          </a>
          <span :if={!@facts.discogs} class="text-faint">not linked</span>
        </li>
        <li :if={@facts.collection == []} id={"#{@id_prefix}web-your-discogs"}>
          <span class="text-muted">Your collection</span>
          <span class="text-faint">not in it</span>
        </li>
      </ul>

      <div
        :if={@facts.collection != []}
        id={"#{@id_prefix}web-your-discogs"}
        class="mt-2 space-y-2 text-sm"
      >
        <div :for={{label, rows} <- collection_groups(@facts.collection)} class="space-y-1">
          <p class="text-muted">Your collection: {label}</p>
          <ul class="list-disc space-y-0.5 pl-5">
            <li :for={row <- rows} data-discogs={row.item.discogs_release_id}>
              <a
                href={"https://www.discogs.com/release/#{row.item.discogs_release_id}"}
                target="_blank"
                rel="noopener"
                class="link"
              >
                {collection_edition(row.item)}
              </a>
            </li>
          </ul>
        </div>
      </div>
    </.block>
    """
  end

  defp file_technical(assigns) do
    ~H"""
    <.block
      id={"#{@id_prefix}technical"}
      title="Technical"
      embedded?={@embedded?}
      section_class={@section_class}
      heading_class={@heading_class}
      summary={@technical_summary}
    >
      <dl class={[
        "grid gap-x-4 gap-y-2 text-sm",
        @embedded? && "grid-cols-2 sm:grid-cols-4",
        !@embedded? && "grid-cols-2 sm:grid-cols-4 gap-x-6"
      ]}>
        <.fact label="Format">{format(@file)}</.fact>
        <.fact label="Duration">{Format.duration(@file.duration_ms)}</.fact>
        <.fact label="Bitrate">{@file.bitrate && "#{round(@file.bitrate / 1000)} kbps"}</.fact>
        <.fact label="Sample rate">
          {@file.sample_rate && "#{@file.sample_rate / 1000} kHz"}
        </.fact>
        <.fact label="Bit depth">{@file.bit_depth && "#{@file.bit_depth}-bit"}</.fact>
        <.fact label="Channels">{channels(@file.channels)}</.fact>
        <.fact label="Size">{Format.size(@file.size)}</.fact>
        <.fact label="Modified">{Format.datetime(@file.mtime)}</.fact>
      </dl>
    </.block>
    """
  end

  defp file_snapshots(assigns) do
    ~H"""
    <.block
      id={"#{@id_prefix}snapshots"}
      title="Tag Snapshots"
      embedded?={@embedded?}
      section_class={@section_class}
      heading_class={@heading_class}
      summary={@snapshot_summary}
    >
      <div :if={@baseline} id={"#{@id_prefix}baseline"} class="text-sm">
        <p class={[@embedded? && "text-subtle"]}>
          <.icon name="hero-shield-check" class="size-4 text-success" />
          <%= if @embedded? do %>
            Baseline {Format.datetime(@baseline.inserted_at)}
            <span class="text-faint">
              · {if @file.audio_hash == @baseline.audio_hash,
                do: "audio unchanged",
                else: "audio changed"}
            </span>
          <% else %>
            Baseline taken {Format.datetime(@baseline.inserted_at)}. The file as Cantella first found
            it can be restored byte for byte.
          <% end %>
        </p>
        <dl class={[
          "mt-2 grid gap-x-6 gap-y-2",
          @embedded? && "grid-cols-1 sm:grid-cols-2",
          !@embedded? && "mt-3 grid-cols-1 sm:grid-cols-3"
        ]}>
          <.fact label="Snapshot size">{Format.size(@baseline.skeleton_size)}</.fact>
          <.fact label="Audio Payload hash">
            <span class="font-mono text-xs">{short_hash(@baseline.audio_hash)}</span>
          </.fact>
          <.fact :if={!@embedded?} label="Audio since then">
            {if @file.audio_hash == @baseline.audio_hash, do: "Unchanged", else: "Changed"}
          </.fact>
        </dl>
      </div>
      <p
        :if={!@baseline && @file.snapshot_error}
        id={"#{@id_prefix}no-snapshot"}
        class="text-sm text-warning"
      >
        No Tag Snapshot: {@file.snapshot_error}. Cantella won't change this file's tags.
      </p>
      <p
        :if={!@baseline && !@file.snapshot_error}
        id={"#{@id_prefix}snapshot-pending"}
        class="text-sm text-subtle"
      >
        Not taken yet. It's taken when the file's details are read.
      </p>
    </.block>
    """
  end

  defp file_values(assigns) do
    ~H"""
    <.block
      :if={@value_rows != []}
      id={"#{@id_prefix}values"}
      title="Track values"
      embedded?={@embedded?}
      section_class={@section_class}
      heading_class={@heading_class}
      summary={"#{length(@value_rows)}"}
    >
      <.values_table
        id={"#{@id_prefix}file-value"}
        rows={@value_rows}
        release_id={@track && @track.release_id}
        track_id={@file.track_id}
        can_edit={@can_edit}
      />
    </.block>
    """
  end

  defp file_tags(assigns) do
    ~H"""
    <.block
      id={"#{@id_prefix}tags"}
      title="Tags"
      embedded?={@embedded?}
      section_class={@section_class}
      heading_class={@heading_class}
      summary={tags_summary(@file)}
    >
      <:extra>{@file.tag_format}</:extra>
      <p :if={@file.tags == %{}} class="text-sm text-subtle">No tags.</p>
      <div
        :if={@file.tags != %{}}
        class={[@embedded? && "max-h-56 overflow-y-auto rounded-lg bg-base-200/40 px-2"]}
      >
        <table class="w-full text-sm">
          <tbody class="divide-y divide-base-200">
            <tr :for={{key, values} <- Enum.sort_by(@file.tags, &String.downcase(elem(&1, 0)))}>
              <th class="w-1/3 py-1 pr-3 text-left align-top font-mono text-xs font-normal text-subtle">
                {key}
              </th>
              <td class="py-1 break-words">
                <div :for={value <- values}>{value}</div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </.block>
    """
  end

  defp file_history(assigns) do
    ~H"""
    <.block
      id={"#{@id_prefix}history"}
      title="History"
      embedded?={@embedded?}
      section_class={@section_class}
      heading_class={@heading_class}
      summary={@history_summary}
    >
      <p :if={@versions == []} class="text-sm text-subtle">
        Nothing recorded yet. History starts when the file's details are first read.
      </p>
      <ol class={[
        "space-y-2 text-sm",
        @embedded? && "max-h-48 overflow-y-auto"
      ]}>
        <li
          :for={version <- @versions}
          id={"#{@id_prefix}version-#{version.id}"}
          data-kind={version.kind}
          class="flex gap-2.5"
        >
          <.icon name={version_icon(version.kind)} class="mt-0.5 size-4 shrink-0 text-muted" />
          <div class="min-w-0">
            <p>{version_text(version)}</p>
            <p class="text-xs text-muted">
              {Format.datetime(version.inserted_at)}
              <span :if={version.tag_snapshot_id}>· Tag Snapshot kept</span>
              <.link
                :if={version.details["tag_change_id"]}
                navigate={~p"/tags/changes/#{version.details["tag_change_id"]}"}
                class="link"
              >
                · See the change
              </.link>
            </p>
          </div>
        </li>
      </ol>
    </.block>
    """
  end

  defp file_pictures(assigns) do
    ~H"""
    <.block
      :if={@file.pictures != []}
      id={"#{@id_prefix}pictures"}
      title="Embedded pictures"
      embedded?={@embedded?}
      section_class={@section_class}
      heading_class={@heading_class}
      summary={"#{length(@file.pictures)}"}
    >
      <ul class="space-y-1 text-sm">
        <li :for={picture <- @file.pictures}>
          {picture["type"]} · {picture["mime"]} · {Format.size(picture["size"])}
          <span :if={picture["width"]}>· {picture["width"]}×{picture["height"]}</span>
          <span :if={picture["description"] not in [nil, ""]} class="text-muted">
            · {picture["description"]}
          </span>
        </li>
      </ul>
    </.block>
    """
  end
end
