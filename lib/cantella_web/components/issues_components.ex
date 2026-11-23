defmodule CantellaWeb.IssuesComponents do
  @moduledoc """
  The Issues list (`Cantella.Issues`), the same at every level: an
  Artist's Releases, an album's editions, or one Release. Each kind shows
  its count and the Releases it's on, each linking to where it's fixed.
  """
  use CantellaWeb, :html

  attr :id, :string, required: true

  attr :issues, :any,
    required: true,
    doc: "from Issues.for_releases/2; nil before looking, :loading, or :failed"

  attr :level, :atom, values: [:artist, :album, :release], required: true

  def issues_list(assigns) do
    ~H"""
    <section id={@id} class="space-y-4">
      <p :if={@issues == :loading} id={"#{@id}-loading"} class="text-sm text-muted">
        <.icon name="hero-arrow-path" class="size-4 motion-safe:animate-spin" /> Looking for issues…
      </p>

      <p :if={@issues == :failed} id={"#{@id}-failed"} class="text-sm text-error">
        <.icon name="hero-exclamation-circle" class="size-4" />
        Couldn't look for issues. Try opening this again.
      </p>

      <.empty :if={@issues == []} id={"#{@id}-none"}>
        Nothing to fix {scope_phrase(@level)}.
      </.empty>

      <ul :if={is_list(@issues) and @issues != []} class="space-y-3">
        <li
          :for={issue <- @issues}
          id={"#{@id}-#{issue.kind}"}
          data-kind={issue.kind}
          class="panel space-y-2"
        >
          <div class="flex items-start gap-3">
            <.icon name={group_icon(issue.group)} class="mt-0.5 size-5 shrink-0 text-warning" />
            <div class="min-w-0 flex-1">
              <p class="font-medium">{issue.title}</p>
              <p class="text-sm text-muted">{issue.detail}</p>
            </div>
            <span class="text-lg font-semibold tabular-nums">{issue.count}</span>
          </div>

          <ul :if={@level != :release} class="space-y-1 pl-8 text-sm">
            <li :for={row <- issue.releases} data-release={row.release.id}>
              <.link navigate={fix_path(issue.kind, row.release)} class="link">
                {row.release.title}
              </.link>
              <span :if={row.release.year} class="text-muted">· {row.release.year}</span>
              <span class="text-muted">· {row.count}</span>
            </li>
          </ul>

          <p :if={@level == :release} class="pl-8 text-sm">
            <.link patch={fix_path(issue.kind, hd(issue.releases).release)} class="link">
              Fix on {fix_tab_name(issue.kind)}
            </.link>
          </p>
        </li>
      </ul>
    </section>
    """
  end

  defp scope_phrase(:artist), do: "on this artist's Releases"
  defp scope_phrase(:album), do: "on any edition of this album"
  defp scope_phrase(:release), do: "on this Release"

  defp group_icon(:tags), do: "hero-tag"
  defp group_icon(:file_names), do: "hero-document-text"
  defp group_icon(:replaygain), do: "hero-speaker-wave"
  defp group_icon(:artwork), do: "hero-photo"
  defp group_icon(:rips), do: "hero-exclamation-circle"
  defp group_icon(:links), do: "hero-link"

  # Where on a Release each kind is fixed today.
  @fix_tabs %{
    waiting_tags: :files,
    tag_gaps: :metadata,
    tag_differences: :metadata,
    locked_changed: :metadata,
    file_names: :files,
    replaygain: :files,
    artwork: :sources,
    rips: :files,
    link_conflicts: :sources,
    unlinked: :sources,
    grouping: :metadata
  }

  defp fix_path(kind, release),
    do: ~p"/releases/#{release.id}?tab=#{Map.fetch!(@fix_tabs, kind)}"

  defp fix_tab_name(kind),
    do: @fix_tabs |> Map.fetch!(kind) |> Atom.to_string() |> String.capitalize()
end
