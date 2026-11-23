defmodule CantellaWeb.IssuesComponents do
  @moduledoc """
  The Releases with something wrong (`Cantella.Issues.by_release/2`), each
  as a card where its problems are fixed: the same on an Artist's page,
  an album's, and a Release's own (where it's the only card, untitled).
  """
  use CantellaWeb, :html

  attr :id, :string, required: true
  attr :scope, :any, required: true

  attr :entries, :any,
    required: true,
    doc: "from Issues.by_release/2; nil before looking, :loading, or :failed"

  attr :header, :boolean, default: true, doc: "show each card's artwork and title"
  attr :none, :string, default: "Nothing to fix."

  def release_issues(assigns) do
    ~H"""
    <section id={@id} class="space-y-3">
      <p :if={@entries == :loading} id={"#{@id}-loading"} class="text-sm text-muted">
        <.icon name="hero-arrow-path" class="size-4 motion-safe:animate-spin" /> Looking for issues…
      </p>
      <p :if={@entries == :failed} id={"#{@id}-failed"} class="text-sm text-error">
        <.icon name="hero-exclamation-circle" class="size-4" />
        Couldn't look for issues. Try opening this again.
      </p>
      <p :if={@entries == []} id={"#{@id}-none"} class="text-sm text-muted">
        <.icon name="hero-check-circle" class="size-4 text-success" /> {@none}
      </p>

      <.live_component
        :for={entry <- if(is_list(@entries), do: @entries, else: [])}
        module={CantellaWeb.Catalogue.ReleaseIssuesComponent}
        id={"#{@id}-#{entry.release.id}"}
        scope={@scope}
        entry={entry}
        header={@header}
      />
    </section>
    """
  end
end
