defmodule CantellaWeb.AcoustIDComponents do
  @moduledoc """
  Doubtful AcoustID matches: pick which MusicBrainz recording the audio
  is, or None of these.
  """
  use CantellaWeb, :html

  attr :id, :string, required: true
  attr :row, :map, required: true
  attr :title, :boolean, default: true
  attr :heading, :boolean, default: true, doc: "false when the page gives the file its own"

  def doubtful_picker(assigns) do
    ~H"""
    <section id={@id} class="space-y-3 panel">
      <h2 :if={@heading and @title} class="text-sm font-semibold">Which recording is this?</h2>
      <h2 :if={@heading and !@title} class="font-semibold">
        <.link
          :if={@row.release}
          navigate={~p"/releases/#{@row.release.id}"}
          class="hover:underline"
        >
          {heading(@row)}
        </.link>
        <span :if={!@row.release}>{heading(@row)}</span>
        <span :if={@row.fingerprint.score} class="text-xs font-normal text-muted">
          · best score {percent(@row.fingerprint.score)}
        </span>
      </h2>

      <p :if={@row.file} class="text-xs text-muted truncate" title={@row.file.relative_path}>
        <.link navigate={~p"/library/files/#{@row.file.id}"} class="hover:underline">
          {@row.file.relative_path}
        </.link>
      </p>

      <div id={"#{@id}-file"} class="rounded-box bg-base-200 p-2 text-sm">
        <p class="text-xs uppercase text-muted">Your file</p>
        <p>
          <span class="font-medium">{(@row.track && @row.track.title) || "No title tag"}</span>
          <span :if={artist_name(@row)} class="text-muted">by {artist_name(@row)}</span>
        </p>
        <p :if={@row.release} class="text-muted">On “{@row.release.title}”</p>
        <p :if={@row.file && @row.file.duration_ms} class="text-muted">
          Length {CantellaWeb.Format.duration(@row.file.duration_ms)}
        </p>
      </div>
      <p class="text-sm text-muted">
        AcoustID listened to the audio and thinks it is one of these recordings. Pick the one that
        is your song; the percentage is how sure it is.
      </p>

      <ul class="space-y-2">
        <li
          :for={alt <- @row.fingerprint.alternatives}
          id={"acoustid-alt-#{@row.fingerprint.id}-#{alt["recording_id"]}"}
          class="flex items-start gap-3"
        >
          <div class="min-w-0 flex-1 text-sm">
            <p>
              <a
                href={"https://musicbrainz.org/recording/#{alt["recording_id"]}"}
                target="_blank"
                rel="noopener"
                class="link font-medium"
              >
                {alt["title"] || "Untitled recording"}
              </a>
            </p>
            <CantellaWeb.EditionComponents.match_badge score={score(alt["score"])} />
            <p :if={alt["artists"] || alt["duration_ms"]} class="text-xs">
              <span :if={alt["artists"]} class="text-muted">by {alt["artists"]}</span>
              <span :if={alt["duration_ms"]} class={length_class(@row, alt)}>
                · {CantellaWeb.Format.duration(alt["duration_ms"])}{length_note(@row, alt)}
              </span>
            </p>
            <p :if={release_titles(alt) != []} class="text-xs text-muted line-clamp-2">
              On {Enum.join(Enum.take(release_titles(alt), 3), ", ")}
              <span :if={length(release_titles(alt)) > 3}>
                · and {length(release_titles(alt)) - 3} more
              </span>
            </p>
          </div>
          <button
            phx-click="acoustid-confirm"
            phx-value-id={@row.fingerprint.id}
            phx-value-recording={alt["recording_id"]}
            class="btn btn-sm btn-primary shrink-0"
          >
            Yes, this is it
          </button>
        </li>
      </ul>

      <button
        id={"#{@id}-dismiss"}
        phx-click="acoustid-dismiss"
        phx-value-id={@row.fingerprint.id}
        class="btn btn-sm btn-ghost"
      >
        None of these are right
      </button>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true
  attr :musicbrainz?, :boolean, default: true
  attr :heading, :boolean, default: true, doc: "false when the page gives the file its own"

  def unplaced_picker(assigns) do
    ~H"""
    <section id={@id} class="space-y-3 panel">
      <h2 :if={@heading} class="font-semibold">
        {heading(@row)}
        <span :if={@row.fingerprint.score} class="text-xs font-normal text-muted">
          · score {percent(@row.fingerprint.score)}
        </span>
      </h2>

      <p :if={@row.file} class="text-xs text-muted truncate" title={@row.file.relative_path}>
        <.link navigate={~p"/library/files/#{@row.file.id}"} class="hover:underline">
          {@row.file.relative_path}
        </.link>
        <span class="text-subtle"> · no album yet</span>
      </p>

      <p :if={!@musicbrainz?} class="text-sm text-muted">
        Connect MusicBrainz in
        <.link navigate={~p"/settings/integrations"} class="link">Integrations</.link>
        to place this on a release.
      </p>

      <ul :if={@musicbrainz?} class="space-y-2">
        <li
          :for={release <- @row.fingerprint.releases}
          id={"acoustid-release-#{@row.fingerprint.id}-#{release["id"]}"}
          class="flex items-start gap-3"
        >
          <div class="min-w-0 flex-1 text-sm">
            <p>
              <a
                href={"https://musicbrainz.org/release/#{release["id"]}"}
                target="_blank"
                rel="noopener"
                class="link font-medium"
              >
                {release["title"] || "Untitled release"}
              </a>
              <span :if={release["country"]} class="text-xs text-subtle">
                · {release["country"]}
              </span>
            </p>
            <p :if={release["track_count"]} class="text-xs text-muted">
              {release["track_count"]} tracks
            </p>
          </div>
          <button
            phx-click="acoustid-place"
            phx-value-id={@row.fingerprint.id}
            phx-value-release={release["id"]}
            class="btn btn-sm btn-primary shrink-0"
          >
            Yes, put it on this release
          </button>
        </li>
      </ul>
    </section>
    """
  end

  defp heading(%{track: %{title: title}, release: %{title: album}})
       when is_binary(title) and is_binary(album),
       do: "#{album} · #{title}"

  defp heading(%{track: %{title: title}}) when is_binary(title), do: title
  defp heading(%{release: %{title: album}}) when is_binary(album), do: album
  defp heading(%{file: %{relative_path: path}}) when is_binary(path), do: Path.basename(path)
  defp heading(_), do: "Unknown audio"

  defp artist_name(%{release: %{artist: %{name: name}}}), do: name
  defp artist_name(_row), do: nil

  # A recording whose length is within five seconds of the file's fits.
  defp length_gap(%{file: %{duration_ms: mine}}, %{"duration_ms" => theirs})
       when is_integer(mine) and is_integer(theirs),
       do: abs(mine - theirs)

  defp length_gap(_row, _alt), do: nil

  defp length_class(row, alt) do
    case length_gap(row, alt) do
      nil -> "text-muted"
      gap when gap <= 5000 -> "text-success"
      _ -> "text-warning"
    end
  end

  defp length_note(row, alt) do
    case length_gap(row, alt) do
      nil -> ""
      gap when gap <= 5000 -> " (same length as your file)"
      gap -> " (#{div(gap, 1000)}s different from your file)"
    end
  end

  defp release_titles(%{"releases" => releases}) when is_list(releases),
    do: for(%{"title" => title} <- releases, is_binary(title), do: title)

  defp release_titles(_), do: []

  defp score(score) when is_float(score), do: round(score * 100)
  defp score(_), do: nil

  @doc "The file's own title, or its album and track."
  def row_heading(row), do: heading(row)

  defp percent(nil), do: "—"
  defp percent(score) when is_float(score), do: "#{round(score * 100)}%"
  defp percent(_), do: "—"
end
