defmodule CantellaWeb.AttentionComponents do
  @moduledoc """
  Rows of Needs attention: a count, what it is, and where to deal with it.
  Shared by the Overview and the Metadata page (#150).
  """
  use CantellaWeb, :html

  attr :id, :string, required: true
  attr :icon, :string, required: true
  attr :count, :integer, required: true
  attr :title, :string, required: true
  attr :detail, :string, required: true
  attr :navigate, :any, required: true, doc: "where to see them all, or false"
  attr :files, :list, default: [], doc: "a few of the Audio Files, linked directly"
  attr :unit, :any, default: nil, doc: "what the count counts, as {one, many}"
  attr :tone, :string, default: nil, doc: "the icon's colour class; by level when not given"

  @doc """
  One row of Needs you, graded by `Cantella.Severity` from its id: the rows are
  shown wrong first, then differing details, then notes.
  """
  def attention(assigns) do
    level = Cantella.Severity.of_id(assigns.id)

    assigns =
      assigns
      |> assign(:level, level)
      |> assign(:order, Cantella.Severity.rank(level) * 10 + 1)
      |> assign(:tone, assigns.tone || tone_of(level))

    ~H"""
    <li
      id={@id}
      data-level={@level}
      style={"order: #{@order}"}
      class="border-b border-base-300 py-2.5 last:border-b-0"
    >
      <.link :if={@navigate} navigate={@navigate} class="group flex items-center gap-3">
        <.attention_row {assigns} />
      </.link>
      <div :if={!@navigate} class="flex items-center gap-3">
        <.attention_row {assigns} />
      </div>
      <ul :if={@files != []} class="mt-1.5 ml-8 space-y-0.5 text-xs">
        <li :for={file <- @files}>
          <.link
            navigate={~p"/library/files/#{file.id}"}
            id={"#{@id}-file-#{file.id}"}
            class="block truncate text-subtle hover:text-base-content hover:underline"
            title={"#{file.storage_root.name}: #{file.relative_path}"}
          >
            {file.relative_path}
          </.link>
        </li>
        <li :if={@count > length(@files)} class="text-faint">
          and {@count - length(@files)} more
        </li>
      </ul>
    </li>
    """
  end

  defp attention_row(assigns) do
    ~H"""
    <.icon name={@icon} class={["size-5 shrink-0", @tone]} />
    <div class="min-w-0">
      <p class="font-medium group-hover:underline">{@title}</p>
      <p class="truncate text-xs text-muted" title={@detail}>{@detail}</p>
    </div>
    <span class="ml-auto shrink-0 text-right leading-tight">
      <span class="block text-lg font-semibold tabular-nums">{@count}</span>
      <span :if={@unit} class="block text-xs text-faint">{unit_label(@unit, @count)}</span>
    </span>
    """
  end

  defp tone_of(:wrong), do: "text-error"
  defp tone_of(:differs), do: "text-warning"
  defp tone_of(:note), do: "text-muted"

  defp unit_label({one, _many}, 1), do: one
  defp unit_label({_one, many}, _count), do: many

  attr :tagging, :any, required: true

  def tag_conflicts(assigns) do
    ~H"""
    <.attention
      :if={@tagging.conflicts.count > 0}
      id="attention-tag-conflicts"
      unit={{"file", "files"}}
      icon="hero-exclamation-circle"
      count={@tagging.conflicts.count}
      title="Tag conflicts"
      detail="Changed outside Cantella while a tag change was waiting. Choose which to keep."
      navigate={false}
      files={@tagging.conflicts.examples}
    />
    """
  end

  attr :tagging, :any, required: true

  def ready_to_write(assigns) do
    ~H"""
    <.attention
      :if={@tagging.ready.count > 0}
      id="attention-ready-to-write"
      unit={{"file", "files"}}
      icon="hero-pencil-square"
      count={@tagging.ready.count}
      title="Ready to write"
      detail="These files can take their waiting tag changes now. Write or discard them."
      navigate={false}
      files={@tagging.ready.examples}
    />
    """
  end

  attr :tagging, :any, required: true

  def unwritten(assigns) do
    ~H"""
    <.attention
      :if={@tagging.unwritten.count > 0}
      id="attention-unwritten"
      unit={{"file", "files"}}
      icon="hero-pencil-square"
      count={@tagging.unwritten.count}
      title="Unsaved tag changes"
      detail="Edits Cantella couldn't write to these files yet. The catalogue shows them; the files don't."
      navigate={false}
      files={@tagging.unwritten.examples}
    />
    """
  end

  attr :discogs, :any, required: true

  def discogs_candidates(assigns) do
    ~H"""
    <.attention
      :if={@discogs.candidates.count > 0}
      id="attention-discogs-candidates"
      unit={{"artist", "artists"}}
      icon="hero-user-group"
      count={@discogs.candidates.count}
      title="Artists to match to Discogs"
      detail={"Candidates wait for you to choose: #{names(@discogs.candidates)}."}
      navigate={~p"/artists/discogs"}
    />
    """
  end

  attr :discogs, :any, required: true

  def discogs_editions(assigns) do
    ~H"""
    <.attention
      :if={@discogs.editions.count > 0}
      id="attention-discogs-editions"
      unit={{"release", "releases"}}
      icon="hero-queue-list"
      count={@discogs.editions.count}
      title="Editions to find on Discogs"
      detail={"Cantella needs you to pick or find the Discogs release for: #{Enum.map_join(@discogs.editions.examples, ", ", & &1.title)}."}
      navigate={~p"/releases/discogs"}
    />
    """
  end

  attr :musicbrainz, :any, required: true

  def musicbrainz_editions(assigns) do
    ~H"""
    <.attention
      :if={@musicbrainz.editions.count > 0}
      id="attention-musicbrainz-editions"
      unit={{"release", "releases"}}
      icon="hero-queue-list"
      count={@musicbrainz.editions.count}
      title="Editions to find on MusicBrainz"
      detail={"Cantella needs you to pick or find the MusicBrainz release for: #{Enum.map_join(@musicbrainz.editions.examples, ", ", & &1.title)}."}
      navigate={~p"/releases/musicbrainz"}
    />
    """
  end

  attr :suggestions, :any, required: true

  def suggested_values(assigns) do
    ~H"""
    <.attention
      :if={@suggestions.values != [] or @suggestions.grouping != []}
      id="attention-suggested-values"
      tone="text-primary"
      icon="hero-light-bulb"
      count={length(@suggestions.values) + length(@suggestions.grouping)}
      title="Suggested values"
      detail={suggestions_detail(@suggestions)}
      navigate={~p"/releases/suggestions"}
    />
    """
  end

  attr :discogs, :any, required: true

  def discogs_conflicts(assigns) do
    ~H"""
    <.attention
      :if={@discogs.conflicts.count > 0}
      id="attention-discogs-conflicts"
      icon="hero-link"
      count={@discogs.conflicts.count}
      title="Discogs link conflicts"
      detail="Your tags name one Discogs entry but Cantella linked another. Open the list to see what differs and pick the right one."
      navigate={~p"/releases/conflicts/discogs"}
    />
    """
  end

  attr :musicbrainz, :any, required: true

  def musicbrainz_conflicts(assigns) do
    ~H"""
    <.attention
      :if={@musicbrainz.conflicts.count > 0}
      id="attention-musicbrainz-conflicts"
      icon="hero-link"
      count={@musicbrainz.conflicts.count}
      title="MusicBrainz link conflicts"
      detail="Your tags name one MusicBrainz entry but Cantella linked another. Open the list to see what differs and pick the right one."
      navigate={~p"/releases/conflicts/musicbrainz"}
    />
    """
  end

  attr :grouping, :any, required: true

  def grouping(assigns) do
    ~H"""
    <.attention
      :if={@grouping != []}
      id="attention-grouping"
      unit={{"pair", "pairs"}}
      icon="hero-square-2-stack"
      count={length(@grouping)}
      title="Editions to sort out"
      detail={"Tags and choices disagree about which albums these are: #{grouping_titles(@grouping)}."}
      navigate={~p"/releases/#{elem(hd(@grouping).releases, 0).id}"}
    />
    """
  end

  attr :duplicates, :list, required: true, doc: "`ArtistMerge.attention/0`"

  def duplicate_artists(assigns) do
    ~H"""
    <.attention
      :if={@duplicates != []}
      id="attention-duplicate-artists"
      unit={{"artist", "artists"}}
      icon="hero-user-group"
      count={length(@duplicates)}
      title="Duplicate artists"
      detail={"The same artist is in your library twice, so their albums are split: #{duplicate_names(@duplicates)}. Merge them, or say they're different."}
      navigate={~p"/artists/duplicates"}
    />
    """
  end

  defp duplicate_names(groups) do
    names = groups |> Enum.map(&hd(&1).name) |> Enum.take(4) |> Enum.join(", ")
    if length(groups) > 4, do: "#{names} and #{length(groups) - 4} more", else: names
  end

  attr :discogs, :any, required: true

  def discogs_failing(assigns) do
    ~H"""
    <.attention
      :if={@discogs.failing}
      id="attention-discogs-failing"
      icon="hero-signal-slash"
      count={1}
      title="Discogs connection failing"
      detail="Discogs refused the token or hasn't answered for over an hour."
      navigate={~p"/settings/integrations"}
    />
    """
  end

  attr :musicbrainz, :any, required: true

  def musicbrainz_failing(assigns) do
    ~H"""
    <.attention
      :if={@musicbrainz.failing}
      id="attention-musicbrainz-failing"
      icon="hero-signal-slash"
      count={1}
      title="MusicBrainz connection failing"
      detail="MusicBrainz hasn't answered for over an hour."
      navigate={~p"/settings/integrations"}
    />
    """
  end

  attr :acoustid, :any, required: true

  def acoustid_doubtful(assigns) do
    unplaced = Map.get(assigns.acoustid, :unplaced, %{count: 0})
    count = assigns.acoustid.doubtful.count + unplaced.count

    assigns =
      assigns
      |> assign(:identify_count, count)
      |> assign(:unplaced, unplaced)

    ~H"""
    <.attention
      :if={@identify_count > 0}
      id="attention-acoustid-doubtful"
      unit={{"recording", "recordings"}}
      icon="hero-question-mark-circle"
      count={@identify_count}
      title="Recordings to identify"
      detail={identify_detail(@acoustid.doubtful, @unplaced)}
      navigate={~p"/library/acoustid"}
    />
    """
  end

  defp identify_detail(doubtful, unplaced) do
    parts =
      [
        doubtful.count > 0 &&
          "AcoustID wasn't sure which these are: #{doubtful_names(doubtful)}",
        unplaced.count > 0 && "no album yet: #{doubtful_names(unplaced)}"
      ]
      |> Enum.filter(& &1)

    Enum.join(parts, "; ") <> "."
  end

  attr :acoustid, :any, required: true

  def acoustid_failing(assigns) do
    ~H"""
    <.attention
      :if={@acoustid.failing}
      id="attention-acoustid-failing"
      icon="hero-signal-slash"
      count={1}
      title="AcoustID connection failing"
      detail="AcoustID refused the key or hasn't answered for over an hour."
      navigate={~p"/settings/integrations"}
    />
    """
  end

  attr :lastfm, :any, required: true

  def lastfm_refused(assigns) do
    ~H"""
    <.attention
      :if={@lastfm.refused}
      id="attention-lastfm-refused"
      icon="hero-signal-slash"
      count={1}
      title="Last.fm refused the key"
      detail="Check LASTFM_KEY and restart Cantella. Similar artists from Last.fm wait until then."
      navigate={~p"/settings/integrations"}
    />
    """
  end

  attr :tidal, :any, required: true

  def tidal_refused(assigns) do
    ~H"""
    <.attention
      :if={@tidal.refused}
      id="attention-tidal-refused"
      icon="hero-signal-slash"
      count={1}
      title="TIDAL refused the credentials"
      detail="Check TIDAL_CLIENT_ID and TIDAL_CLIENT_SECRET and restart Cantella. Similar artists from TIDAL wait until then."
      navigate={~p"/settings/integrations"}
    />
    """
  end

  attr :apple_music, :any, required: true

  def apple_music_refused(assigns) do
    ~H"""
    <.attention
      :if={@apple_music.refused}
      id="attention-apple-music-refused"
      icon="hero-signal-slash"
      count={1}
      title="Apple Music refused the key"
      detail="Check APPLE_MUSIC_TEAM_ID, APPLE_MUSIC_KEY_ID and APPLE_MUSIC_PRIVATE_KEY and restart Cantella."
      navigate={~p"/settings/integrations"}
    />
    """
  end

  attr :gaps, :list, required: true, doc: "from Suggestions.gaps/1"

  def fill_empty(assigns) do
    assigns = assign(assigns, :fields, assigns.gaps |> Enum.map(&length(&1.gaps)) |> Enum.sum())

    ~H"""
    <.attention
      :if={@fields > 0}
      id="attention-fill-empty"
      tone="text-primary"
      unit={{"field", "fields"}}
      icon="hero-sparkles"
      count={@fields}
      title="Fill where sources agree"
      detail={"#{ngettext("1 field", "%{count} fields", @fields)} on #{ngettext("1 Release", "%{count} Releases", length(@gaps))} that every linked source agrees on — empty or differing. You choose which before anything is written."}
      navigate={~p"/metadata/fill"}
    />
    """
  end

  attr :locked, :map, required: true, doc: "from Locks.attention/0"

  def locked_changed(assigns) do
    ~H"""
    <.attention
      :if={@locked.count > 0}
      id="attention-locked-changed"
      icon="hero-lock-closed"
      count={@locked.count}
      title="Locked field changed"
      detail={"Another tool changed a field you locked, on #{Enum.map_join(@locked.examples, ", ", & &1.title)}. Put it back, or keep the new value."}
      navigate={~p"/releases/#{hd(@locked.examples).id}"}
    />
    """
  end

  attr :hinted, :map, required: true, doc: "from Uncatalogued.hinted/1"

  def uncatalogued_hints(assigns) do
    ~H"""
    <.attention
      :if={@hinted.count > 0}
      id="attention-uncatalogued-hints"
      unit={{"release", "releases"}}
      icon="hero-question-mark-circle"
      count={@hinted.count}
      title="Possibly uncatalogued"
      detail={"No catalogue may ever list these: #{Enum.map_join(@hinted.examples, ", ", & &1.title)}. Mark them, or dismiss the hint, on each Release."}
      navigate={~p"/releases/#{hd(@hinted.examples).id}"}
    />
    """
  end

  defp suggestions_detail(%{values: values, grouping: grouping}) do
    [
      values != [] &&
        "Details to add or check for #{Enum.map_join(Enum.take(values, 3), ", ", & &1.release.title)}",
      grouping != [] && ngettext("1 pair to group", "%{count} pairs to group", length(grouping))
    ]
    |> Enum.filter(& &1)
    |> Enum.join("; ")
    |> Kernel.<>(".")
  end

  defp grouping_titles(disagreements) do
    disagreements
    |> Enum.flat_map(fn %{releases: {a, b}} -> [a.title, b.title] end)
    |> Enum.uniq()
    |> Enum.take(4)
    |> Enum.join(", ")
  end

  defp names(%{count: count, examples: examples}) do
    names = Enum.map_join(examples, ", ", & &1.name)
    if count > length(examples), do: "#{names} and #{count - length(examples)} more", else: names
  end

  defp doubtful_names(%{count: count, examples: examples}) do
    names = Enum.map_join(examples, ", ", &doubtful_label/1)

    if count > length(examples),
      do: "#{names} and #{count - length(examples)} more",
      else: names
  end

  defp doubtful_label(%{track: %{title: title}, release: %{title: album}})
       when is_binary(title) and is_binary(album),
       do: "#{album} · #{title}"

  defp doubtful_label(%{track: %{title: title}}) when is_binary(title), do: title
  defp doubtful_label(%{release: %{title: album}}) when is_binary(album), do: album

  defp doubtful_label(%{file: %{relative_path: path}}) when is_binary(path),
    do: Path.basename(path)

  defp doubtful_label(_), do: "unknown audio"
end
