defmodule CantellaWeb.Catalogue.IssueFixes do
  @moduledoc """
  The fixes for a Release's Issues lines that act on more than its tags:
  rip checks, links that disagree, editions to link, "same album?",
  changed locks and the sources' track tags. Each kind has what its open
  line shows (`load/3`) and what its buttons do (`act/5`); the Release's
  Issues card (`ReleaseIssuesComponent`) holds the state and draws them.
  """
  use CantellaWeb, :html

  import CantellaWeb.CatalogueComponents, only: [edition_line: 1]

  alias Cantella.{Discogs, Editions, MusicBrainz, RipLogs, Suggestions, Tagging}
  alias Cantella.Tagging.{Compilation, Locks}

  @kinds [
    :compilation,
    :damaged,
    :missing_tracks,
    :duplicates,
    :disc_image,
    :rips,
    :link_conflicts,
    :unlinked,
    :grouping,
    :locked_changed,
    :track_tags
  ]

  @doc "The kinds fixed here."
  def kinds, do: @kinds

  @doc "Which kind's line an action belongs to."
  def kind_of("split-" <> _), do: :disc_image
  def kind_of("compilation-" <> _), do: :compilation
  def kind_of("missing-" <> _), do: :missing_tracks
  def kind_of("rips-" <> _), do: :rips
  def kind_of("link-" <> _), do: :link_conflicts
  def kind_of("edition-" <> _), do: :unlinked
  def kind_of("group"), do: :grouping
  def kind_of("lock-" <> _), do: :locked_changed
  def kind_of("tracks-" <> _), do: :track_tags
  def kind_of(_act), do: nil

  ## What an open line shows

  @doc "What `kind`'s open line shows for the Release."
  def load(:disc_image, _scope, release) do
    with {:ok, found} <- Cantella.Splitting.for_release(release),
         {:ok, preview} <- Cantella.Splitting.preview(found) do
      %{preview: preview, error: nil, cue: Path.basename(found.cue_path)}
    else
      {:error, why} ->
        %{preview: nil, error: "Cantella can't split it: #{why}.", cue: nil}

      :none ->
        %{preview: nil, error: "It isn't a disc in one file with a cue sheet any more.", cue: nil}
    end
  end

  def load(:compilation, scope, release) do
    case Compilation.plan(scope, release.id) do
      {:ok, found} -> found
      {:error, _} -> nil
    end
  end

  def load(:damaged, _scope, release) do
    %{
      files:
        for(
          f <- Cantella.Library.Attention.damaged_beside(release.id),
          do: %{id: f.id, path: f.relative_path, why: f.inspection_error || f.integrity_problem}
        ),
      logged: RipLogs.for_release(release.id) != []
    }
  end

  def load(:missing_tracks, scope, release) do
    %{
      tracks: Cantella.Catalogue.MissingTracks.for_release(release.id),
      wanted: Cantella.Acquisition.Upgrades.wanted(release.id),
      can_search:
        Cantella.Authorization.can?(scope, :edit_library) and
          Cantella.Acquisition.configured?()
    }
  end

  def load(:duplicates, _scope, release) do
    for f <- Cantella.Library.Attention.duplicates_of(release.id),
        do: %{id: f.id, path: f.relative_path}
  end

  def load(:rips, _scope, release) do
    files = Map.new(for t <- release.tracks, f <- t.audio_files, do: {f.id, f.relative_path})

    %{
      logs:
        for(
          log <- RipLogs.for_release(release.id),
          log.problems not in [nil, []],
          do: %{name: Path.basename(log.path || "rip log"), problems: log.problems}
        ),
      mismatches:
        for(
          {id, v} <- RipLogs.verifications(release.id),
          v.verdict == :mismatch,
          do: %{path: files[id] || "a file", reason: v.reason}
        )
    }
  end

  def load(:link_conflicts, scope, release) do
    rows = Cantella.LinkConflicts.for_release(release)
    for {source, row} <- rows, do: Cantella.LinkConflicts.request_details(scope, source, [row])

    for {source, row} <- rows,
        do: %{source: source, conflict: row.link, current: row.current, row: row}
  end

  def load(:unlinked, _scope, release) do
    for {source, mod} <- [{"discogs", Discogs}, {"musicbrainz", MusicBrainz}],
        mod.configured?(),
        is_nil(mod.linked("release", release.id)),
        is_nil(mod.conflict("release", release.id)) do
      search = Editions.search_for(release.id, source)

      %{
        source: source,
        searched?: search != nil and search.searched_at != nil,
        candidates:
          if(search,
            do: search.candidates |> Enum.reject(& &1.rejection) |> Enum.take(5),
            else: []
          )
      }
    end
  end

  def load(:grouping, _scope, release) do
    for %{releases: {a, b}, sources: sources} <- Suggestions.grouping(release_id: release.id) do
      %{other: if(a.id == release.id, do: b, else: a), sources: sources}
    end
  end

  def load(:locked_changed, _scope, release) do
    for row <- Tagging.release_value_rows(release),
        row.changed != nil,
        do: %{
          lock_id: row.lock.id,
          field: row.field,
          label: Tagging.label(row.field),
          locked: row.lock.value,
          now: row.changed
        }
  end

  def load(:track_tags, _scope, release) do
    changes =
      for %{track: track, changes: changes} <- Suggestions.tracks_for_release(release),
          change <- changes,
          change.kind in [:gap, :differs],
          do: Map.put(change, :track, track)

    %{
      gaps: Enum.filter(changes, &(&1.kind == :gap)),
      differs: Enum.filter(changes, &(&1.kind == :differs)),
      which: nil,
      plan: nil
    }
  end

  ## What a line's buttons do

  @doc """
  Runs one of a line's actions. `{:started, kind}` when the problem should
  now go (shown as running until it does), `{:detail, kind, detail}` with
  the line's new detail (a preview), or `{:error, kind, text}`.
  """
  def act("split-go", _params, scope, release, _detail),
    do: started(:disc_image, Cantella.Splitting.start(scope, release), "It couldn't be started.")

  def act("compilation-go", _params, scope, release, _detail) do
    case Compilation.plan(scope, release.id) do
      {:ok, found} ->
        started(
          :compilation,
          Compilation.create(scope, release.id, found),
          "It couldn't be written."
        )

      {:error, _} ->
        {:error, :compilation, "These don't look like one compilation any more."}
    end
  end

  def act("missing-want", _params, scope, release, _detail) do
    case Cantella.Acquisition.Upgrades.complete(scope, release) do
      {:ok, _wanted} -> {:detail, :missing_tracks, load(:missing_tracks, scope, release)}
      {:error, :unauthorized} -> {:error, :missing_tracks, "Only Editors can fix this."}
    end
  end

  def act("missing-accept", _params, scope, release, _detail) do
    result = Cantella.Catalogue.MissingTracks.accept(scope, release.id)
    send(self(), :issues_changed)
    started(:missing_tracks, result, "That didn't work.")
  end

  def act("rips-verify", _params, scope, release, _detail),
    do: started(:rips, RipLogs.verify_now(scope, release.id), "Couldn't check them.")

  def act("rips-read", _params, scope, release, _detail),
    do: started(:rips, RipLogs.read_again(scope, release.id), "Couldn't read them.")

  def act("link-resolve", %{"source" => source, "id" => id, "choice" => choice}, scope, _r, _d)
      when choice in ["use", "keep"] do
    mod = if source == "discogs", do: Discogs, else: MusicBrainz

    started(
      :link_conflicts,
      mod.resolve(scope, id, String.to_existing_atom(choice)),
      "That didn't work."
    )
  end

  def act("edition-choose", %{"id" => id}, scope, _release, _detail),
    do: started(:unlinked, Editions.choose(scope, id), "That couldn't be linked.")

  def act("edition-none", %{"source" => source}, scope, release, _detail)
      when source in ["discogs", "musicbrainz"],
      do: started(:unlinked, Editions.dismiss(scope, release.id, source), "That didn't work.")

  def act("edition-search", %{"source" => source} = params, scope, release, _detail)
      when source in ["discogs", "musicbrainz"] do
    query = if params["query"] in [nil, ""], do: nil, else: params["query"]

    started(
      :unlinked,
      Editions.search_again(scope, release.id, source, query),
      "Couldn't search."
    )
  end

  def act("edition-add", %{"source" => source, "url" => url}, scope, release, _detail)
      when source in ["discogs", "musicbrainz"] do
    mod = if source == "discogs", do: Discogs, else: MusicBrainz
    started(:unlinked, mod.add_release_link(scope, release.id, url), "That isn't a release link.")
  end

  def act("group", %{"other" => other, "same" => same}, scope, release, _detail),
    do:
      started(
        :grouping,
        Suggestions.group(scope, release.id, other, same == "true"),
        "That didn't work."
      )

  def act("lock-keep", %{"lock" => lock_id}, scope, _release, _detail),
    do: started(:locked_changed, Locks.keep_new(scope, lock_id), "That didn't work.")

  # Putting a locked value back writes it past the lock, after a preview.
  def act("lock-preview", %{"lock" => lock_id}, scope, release, rows) do
    with %{} = lock <- Locks.get(lock_id),
         {:ok, editor} <- Tagging.editor(scope, release.id) do
      field = Enum.find(Tagging.fields(), &(Atom.to_string(&1) == lock.field))
      value = put_back_value(field, lock.value)

      edits =
        if lock.track_id,
          do: %{release: %{}, tracks: %{lock.track_id => %{field => value}}},
          else: %{release: %{field => value}, tracks: %{}}

      {:ok, plan} = Tagging.plan(scope, editor.release, edits, ignore_locks: true)

      {:detail, :locked_changed,
       Enum.map(rows, &if(&1.lock_id == lock_id, do: Map.put(&1, :plan, plan), else: &1))}
    else
      _ -> {:error, :locked_changed, "That lock is gone."}
    end
  end

  def act("lock-write", %{"lock" => lock_id}, scope, release, rows) do
    case Enum.find(rows, &(&1.lock_id == lock_id))[:plan] do
      %{} = plan ->
        started(
          :locked_changed,
          Tagging.create_change(scope, release, plan),
          "It couldn't be written."
        )

      nil ->
        {:error, :locked_changed, "Preview it first."}
    end
  end

  # The sources' track tags: the gaps, or the values that differ, all at once.
  def act("tracks-preview", %{"which" => which}, scope, release, detail)
      when which in ["gaps", "differs"] do
    changes = if which == "gaps", do: detail.gaps, else: detail.differs
    wanted = changes |> Enum.map_join(",", & &1.key) |> Suggestions.parse_wanted()

    with {:ok, editor} <- Tagging.editor(scope, release.id),
         tracks when tracks != %{} <- Suggestions.track_edits(editor.release, wanted),
         {:ok, plan} <- Tagging.plan(scope, editor.release, %{release: %{}, tracks: tracks}) do
      accepted = Suggestions.accepted(editor.release, wanted)
      {:detail, :track_tags, %{detail | which: which, plan: Map.put(plan, :accepted, accepted)}}
    else
      _ -> {:error, :track_tags, "Those suggestions no longer apply."}
    end
  end

  def act("tracks-write", _params, scope, release, %{plan: %{} = plan}) do
    result =
      Tagging.create_change(scope, release, plan,
        details: %{"accepted" => Map.get(plan, :accepted, %{})}
      )

    started(:track_tags, result, "They couldn't be written.")
  end

  def act(_action, _params, _scope, _release, _detail),
    do: {:error, nil, "That can't be done here."}

  # A lock holds its value as shown: "3 of 12", "Yes", "Jazz, Metal".
  defp put_back_value(_field, nil), do: nil
  defp put_back_value(:compilation, shown), do: shown == "Yes"

  defp put_back_value(:genre, shown),
    do: shown |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

  defp put_back_value(field, shown) when field in [:track, :disc] do
    case Integer.parse(shown) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp put_back_value(_field, shown), do: shown

  # A track's samples at 44.1 kHz, as 5:22.
  defp track_length(samples) do
    seconds = div(samples, 44_100)
    "#{div(seconds, 60)}:#{seconds |> rem(60) |> to_string() |> String.pad_leading(2, "0")}"
  end

  defp started(kind, :ok, _text), do: {:started, kind}
  defp started(kind, {:ok, _}, _text), do: {:started, kind}

  defp started(kind, {:error, :unauthorized}, _text),
    do: {:error, kind, "Only Editors can fix this."}

  defp started(kind, {:error, text}, _fallback) when is_binary(text), do: {:error, kind, text}
  defp started(kind, _result, text), do: {:error, kind, text}

  ## Drawing an open line

  attr :kind, :atom, required: true
  attr :detail, :any, required: true
  attr :id, :string, required: true
  attr :release, :map, required: true
  attr :myself, :any, required: true

  def body(%{kind: :disc_image} = assigns) do
    ~H"""
    <p :if={@detail.error} class="text-warning">{@detail.error}</p>
    <div :if={@detail.preview} class="space-y-2">
      <p class="text-subtle">
        One FLAC for the whole disc, with <span class="font-mono">{@detail.cue}</span>
        giving where each of its {length(@detail.preview.plan)} tracks starts. Splitting
        writes {length(@detail.preview.plan)} FLAC files beside it without changing a sample,
        proves they join back into exactly the image, and only then moves the image to the
        Recycle Bin. Its cue sheet and log stay where they are.
      </p>
      <ol class="max-h-56 space-y-0.5 overflow-y-auto font-mono">
        <li :for={track <- @detail.preview.plan}>
          {track.number |> to_string() |> String.pad_leading(2, "0")} · {track.title ||
            "Track #{track.number}"}
          <span class="text-muted">{track_length(track.samples)}</span>
        </li>
      </ol>
      <p :if={!@detail.preview.bin?} id={"#{@id}-split-bin"} class="text-warning">
        Set a Recycle Bin in Settings → Storage Roots first: the image goes there.
      </p>
      <.act_button
        :if={@detail.preview.bin?}
        id={"#{@id}-split-go"}
        act="split-go"
        myself={@myself}
        primary
      >
        Split into {length(@detail.preview.plan)} tracks
      </.act_button>
    </div>
    """
  end

  def body(%{kind: :compilation} = assigns) do
    ~H"""
    <div class="space-y-2">
      <p>
        These {length(@detail.tracks)} tracks share a folder and the album name <span class="font-medium">{@detail.title}</span>, but each file says its own artist made
        the whole album. So they show as separate albums.
      </p>
      <ol id={"#{@id}-compilation-tracks"} class="max-h-56 space-y-0.5 overflow-y-auto">
        <li :for={t <- @detail.tracks}>
          {t.number}. {t.title} <span class="text-muted">· {t.artist}</span>
        </li>
      </ol>
      <p>
        This sets Album Artist to <span class="font-medium">Various Artists</span>
        and marks it as a compilation in {ngettext(
          "1 file",
          "%{count} files",
          length(@detail.plan.files)
        )}. Each track keeps its
        own artist. You can undo it in Tag History.
      </p>
      <p :if={@detail.plan.unwritable != []} class="text-warning">
        {ngettext(
          "1 file can't be written: it stays as it is.",
          "%{count} files can't be written: they stay as they are.",
          length(@detail.plan.unwritable)
        )}
      </p>
      <.act_button
        :if={@detail.plan.files != []}
        id={"#{@id}-compilation-go"}
        act="compilation-go"
        myself={@myself}
        primary
      >
        Make it one album
      </.act_button>
    </div>
    """
  end

  def body(%{kind: :damaged} = assigns) do
    ~H"""
    <ul class="space-y-0.5">
      <li :for={f <- @detail.files} id={"#{@id}-damaged-#{f.id}"}>
        <.link navigate={~p"/library/files/#{f.id}"} class="font-mono link">
          {Path.basename(f.path)}
        </.link>:
        <span class="text-subtle">{f.why}</span>
      </li>
    </ul>
    <p>
      Cantella can't repair these. Put back a good copy from a backup, or rip the track again{if @detail.logged,
        do: " (its rip log is here, so the new rip is checked against it)",
        else: ""}. The next scan reads it.
    </p>
    """
  end

  def body(%{kind: :missing_tracks} = assigns) do
    ~H"""
    <ul class="space-y-0.5 font-mono">
      <li :for={t <- @detail.tracks}>
        <span :if={t.number}>{if t.disc > 1, do: "#{t.disc}-"}{t.number} · </span>{t.title}
      </li>
    </ul>
    <p>
      Add the files and they're picked up by the next scan. If this is all you have, say so and
      Cantella stops asking until something else goes missing.
    </p>
    <p :if={@detail.wanted} id={"#{@id}-missing-wanted"}>
      Wanted: Cantella is searching for a complete copy. It's imported beside what you have,
      and nothing you hold is changed or deleted.
      <.link navigate={~p"/wanted?tab=cutoff"} class="link">See it on Wanted</.link>
    </p>
    <.act_button
      :if={@detail.can_search and !@detail.wanted}
      id={"#{@id}-missing-want"}
      act="missing-want"
      myself={@myself}
      primary
    >
      Search for a complete copy
    </.act_button>
    <.act_button id={"#{@id}-missing-accept"} act="missing-accept" myself={@myself}>
      This is all I have
    </.act_button>
    """
  end

  def body(%{kind: :duplicates} = assigns) do
    ~H"""
    <ul class="space-y-0.5">
      <li :for={f <- @detail} id={"#{@id}-duplicate-#{f.id}"}>
        <.link navigate={~p"/library/files/#{f.id}"} class="font-mono link">{f.path}</.link>
      </li>
    </ul>
    <p>
      Cantella only points these out. If one is a spare copy, remove it yourself; the next scan
      notices.
    </p>
    """
  end

  def body(%{kind: :rips} = assigns) do
    ~H"""
    <ul class="space-y-0.5">
      <li :for={log <- @detail.logs}>
        <span class="font-mono">{log.name}</span>: {Enum.join(log.problems, "; ")}
      </li>
      <li :for={m <- @detail.mismatches}>
        <span class="font-mono">{m.path}</span>: doesn't match its log<span :if={m.reason}> ({m.reason})</span>
      </li>
    </ul>
    <div class="flex flex-wrap gap-2">
      <.act_button id={"#{@id}-rips-verify"} act="rips-verify" myself={@myself} primary>
        Check the files against their logs again
      </.act_button>
      <.act_button id={"#{@id}-rips-read"} act="rips-read" myself={@myself}>
        Read the logs again
      </.act_button>
    </div>
    """
  end

  def body(%{kind: :link_conflicts} = assigns) do
    ~H"""
    <div :for={c <- @detail} class="space-y-1" data-source={c.source}>
      <p class="font-medium">{source_name(c.source)}</p>
      <CantellaWeb.LinkConflictComponents.conflict_detail
        id={"#{@id}-#{c.source}"}
        source={c.source}
        row={c.row}
      >
        <:use_action>
          <.act_button
            id={"#{@id}-#{c.source}-use"}
            act="link-resolve"
            values={%{source: c.source, id: c.conflict.id, choice: "use"}}
            myself={@myself}
            primary={c.row.compare.verdict.favours != :current}
          >
            Use {if c.conflict.origin == :disc_id, do: "the rip log's", else: "the tags'"} release: “{c.conflict.name ||
              c.conflict.external_id}”
          </.act_button>
        </:use_action>
        <:keep_action>
          <.act_button
            :if={c.current}
            id={"#{@id}-#{c.source}-keep"}
            act="link-resolve"
            values={%{source: c.source, id: c.conflict.id, choice: "keep"}}
            myself={@myself}
            primary={c.row.compare.verdict.favours == :current}
          >
            Keep the link: “{c.current.name || c.current.external_id}”
          </.act_button>
        </:keep_action>
      </CantellaWeb.LinkConflictComponents.conflict_detail>
    </div>
    """
  end

  def body(%{kind: :unlinked} = assigns) do
    ~H"""
    <div :for={s <- @detail} class="space-y-1.5" data-source={s.source}>
      <p class="font-medium">{source_name(s.source)}</p>
      <p :if={s.candidates == [] and s.searched?} class="text-muted">Nothing found.</p>
      <p :if={!s.searched?} class="text-muted">Not searched yet.</p>
      <ul :if={s.candidates != []} class="space-y-1">
        <li
          :for={c <- s.candidates}
          id={"#{@id}-candidate-#{c.id}"}
          class="flex flex-wrap items-center gap-x-2"
        >
          <a href={source_url(s.source, c)} target="_blank" rel="noopener" class="link">{c.title}</a>
          <span class="text-muted">{candidate_line(c)}</span>
          <span :for={a <- c.agrees} class="text-success">✓ {a}</span>
          <span :for={d <- c.disagrees} class="text-warning">✗ {d}</span>
          <.act_button
            id={"#{@id}-choose-#{c.id}"}
            act="edition-choose"
            values={%{id: c.id}}
            myself={@myself}
            primary
          >
            This is mine
          </.act_button>
        </li>
      </ul>
      <div class="flex flex-wrap items-center gap-2">
        <.act_button
          :if={s.candidates != []}
          id={"#{@id}-#{s.source}-none"}
          act="edition-none"
          values={%{source: s.source}}
          myself={@myself}
        >
          None of these
        </.act_button>
        <form phx-submit="fix" phx-target={@myself} class="flex items-center gap-1">
          <input type="hidden" name="act" value="edition-search" />
          <input type="hidden" name="source" value={s.source} />
          <input type="text" name="query" placeholder="Search for…" class="input input-xs w-44" />
          <button id={"#{@id}-#{s.source}-search"} class="btn btn-xs">Search</button>
        </form>
        <form phx-submit="fix" phx-target={@myself} class="flex items-center gap-1">
          <input type="hidden" name="act" value="edition-add" />
          <input type="hidden" name="source" value={s.source} />
          <input
            type="text"
            name="url"
            placeholder={"#{source_name(s.source)} release link"}
            class="input input-xs w-56"
          />
          <button id={"#{@id}-#{s.source}-add"} class="btn btn-xs">Link</button>
        </form>
      </div>
    </div>
    """
  end

  def body(%{kind: :grouping} = assigns) do
    ~H"""
    <div :for={g <- @detail} class="flex flex-wrap items-center gap-2">
      <span>
        <.link navigate={~p"/releases/#{g.other.id}"} class="link">{g.other.title}</.link>
        <span class="text-muted">({edition_line(g.other)})</span>
        · {Enum.map_join(g.sources, " and ", &source_name/1)} say it's the same album
      </span>
      <.act_button
        id={"#{@id}-same-#{g.other.id}"}
        act="group"
        values={%{other: g.other.id, same: "true"}}
        myself={@myself}
        primary
      >
        Same album
      </.act_button>
      <.act_button
        id={"#{@id}-apart-#{g.other.id}"}
        act="group"
        values={%{other: g.other.id, same: "false"}}
        myself={@myself}
      >
        Not the same
      </.act_button>
    </div>
    """
  end

  def body(%{kind: :locked_changed} = assigns) do
    ~H"""
    <div :for={row <- @detail} class="space-y-1" data-lock={row.lock_id}>
      <p>
        <span class="capitalize"><.tag_name field={row.field} /></span>: locked as <span class="font-medium">{row.locked || "empty"}</span>, the files now say
        <span class="font-medium">{row.now || "empty"}</span>
      </p>
      <div class="flex flex-wrap items-center gap-2">
        <.act_button
          id={"#{@id}-lock-keep-#{row.lock_id}"}
          act="lock-keep"
          values={%{lock: row.lock_id}}
          myself={@myself}
        >
          Keep the files' value
        </.act_button>
        <.act_button
          :if={!row[:plan]}
          id={"#{@id}-lock-preview-#{row.lock_id}"}
          act="lock-preview"
          values={%{lock: row.lock_id}}
          myself={@myself}
          primary
        >
          Put the locked value back…
        </.act_button>
        <span :if={row[:plan]} class="text-subtle">
          {ngettext("1 file will change", "%{count} files will change", length(row.plan.files))}
        </span>
        <.act_button
          :if={row[:plan]}
          id={"#{@id}-lock-write-#{row.lock_id}"}
          act="lock-write"
          values={%{lock: row.lock_id}}
          myself={@myself}
          primary
        >
          Write it back
        </.act_button>
      </div>
    </div>
    """
  end

  def body(%{kind: :track_tags} = assigns) do
    ~H"""
    <div class="space-y-2">
      <div :if={@detail.gaps != []} class="space-y-1">
        <p class="font-medium">
          {ngettext(
            "1 empty track tag to fill",
            "%{count} empty track tags to fill",
            length(@detail.gaps)
          )}
        </p>
        <.track_changes changes={@detail.gaps} />
        <.act_button
          :if={@detail.which != "gaps"}
          id={"#{@id}-tracks-gaps"}
          act="tracks-preview"
          values={%{which: "gaps"}}
          myself={@myself}
          primary
        >
          Fill them…
        </.act_button>
      </div>

      <div :if={@detail.differs != []} class="space-y-1">
        <p class="font-medium">
          {ngettext(
            "1 track tag the sources say differently",
            "%{count} track tags the sources say differently",
            length(@detail.differs)
          )}
        </p>
        <.track_changes changes={@detail.differs} />
        <.act_button
          :if={@detail.which != "differs"}
          id={"#{@id}-tracks-differs"}
          act="tracks-preview"
          values={%{which: "differs"}}
          myself={@myself}
        >
          Use the sources' values…
        </.act_button>
      </div>

      <div :if={@detail.plan} class="flex flex-wrap items-center gap-2">
        <span class="text-subtle">
          {ngettext("1 file will change", "%{count} files will change", length(@detail.plan.files))}
        </span>
        <.act_button id={"#{@id}-tracks-write"} act="tracks-write" myself={@myself} primary>
          Write {if @detail.which == "gaps", do: "the empty tags", else: "the sources' values"}
        </.act_button>
      </div>
    </div>
    """
  end

  attr :changes, :list, required: true

  defp track_changes(assigns) do
    ~H"""
    <ul class="max-h-40 space-y-0.5 overflow-y-auto">
      <li :for={c <- @changes}>
        {c.track.track_number}. {c.track.title} · <.tag_name field={c.field} />:
        <span class="text-muted">{Tagging.shown(c.field, c.ours) || "empty"}</span>
        → {Tagging.shown(c.field, c.theirs)}
      </li>
    </ul>
    """
  end

  attr :id, :string, required: true
  attr :act, :string, required: true
  attr :values, :map, default: %{}
  attr :myself, :any, required: true
  attr :primary, :boolean, default: false
  slot :inner_block, required: true

  defp act_button(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      phx-click="fix"
      phx-value-act={@act}
      {for {k, v} <- @values, do: {"phx-value-#{k}", v}}
      phx-target={@myself}
      class={["btn btn-xs", @primary && "btn-primary"]}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  defp candidate_line(c) do
    [
      c.year,
      c.country,
      Enum.join(c.formats, ", "),
      Enum.join(c.labels, ", "),
      Enum.join(c.catnos, ", ")
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end

  defp source_name("discogs"), do: "Discogs"
  defp source_name("musicbrainz"), do: "MusicBrainz"
  defp source_name(other), do: Suggestions.source_name(other)

  defp source_url("discogs", link), do: Discogs.url(link)
  defp source_url("musicbrainz", link), do: MusicBrainz.url(link)
end
