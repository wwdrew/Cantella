defmodule CantellaWeb.MetadataFillLive do
  @moduledoc """
  Fill where sources agree (#150): fields the files leave empty or hold
  differently, when every linked source gives the same value. Each ticked
  to start; an Editor unticks any, then writes: one Tag Change per Release.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents
  import CantellaWeb.WorklistComponents

  alias Cantella.{Suggestions, Tagging}

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, fillable} = Suggestions.fillable(socket.assigns.current_scope)

    chosen =
      MapSet.new(for %{release: r, gaps: gaps} <- fillable, g <- gaps, do: key(r.id, g.field))

    {:ok,
     socket
     |> init()
     |> assign(page_title: "Fill where sources agree", fillable: fillable, chosen: chosen)}
  end

  defp key(release_id, field), do: "#{release_id}:#{field}"

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        releases: chosen_releases(assigns.chosen),
        artists: by_artist(assigns.fillable)
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:fill} />
      <.header eyebrow="Manage" icon="hero-tag">Fill gaps</.header>

      <.help_panel
        id="fill-help"
        steps={[
          "Click an artist to open it.",
          "Each line is a tag that is empty or different in your files, where every source you've linked says the same thing.",
          "Everything starts ticked. Untick anything you don't want.",
          "Press the \"Write\" button at the bottom to put the ticked values into your files."
        ]}
        note="Your files are only changed when you press Write, and every write can be undone from Tag history."
      >
        These are the safest fixes: Discogs and MusicBrainz agree with each other, so Cantella is
        confident about the value.
      </.help_panel>

      <.empty :if={@fillable == []} id="fill-empty">
        No fields that sources agree on.
      </.empty>

      <form
        :if={@fillable != []}
        id="fill-form"
        phx-change="choose"
        phx-submit="fill"
        class="space-y-4"
      >
        <div class="space-y-2">
          <.artist_fold
            :for={artist <- @artists}
            id={"fill-artist-#{artist.key}"}
            group={artist}
            open={@open}
            keep
          >
            <:summary :let={group}>
              {ngettext("1 release to fill", "%{count} releases to fill", length(group.rows))} · {ngettext(
                "1 field",
                "%{count} fields",
                Enum.sum(Enum.map(group.rows, &length(&1.gaps)))
              )}
            </:summary>
            <.item_fold
              :for={%{release: release, gaps: gaps} <- artist.rows}
              id={"fill-#{release.id}"}
              key={release.id}
              folded={@folded}
              keep
            >
              <:header>
                <span class="font-medium">{release.title}</span>
                <span class="text-xs text-muted">
                  {CantellaWeb.CatalogueComponents.edition_line(release)}
                </span>
                <span class="ml-auto text-xs text-muted">
                  {ngettext("1 field", "%{count} fields", length(gaps))}
                </span>
              </:header>
              <ul class="space-y-1 text-sm">
                <li :for={gap <- gaps}>
                  <label class="flex items-start gap-2">
                    <input
                      type="checkbox"
                      name="chosen[]"
                      value={key(release.id, gap.field)}
                      checked={MapSet.member?(@chosen, key(release.id, gap.field))}
                      class="checkbox checkbox-sm mt-0.5"
                    />
                    <span class="w-36 shrink-0 capitalize text-subtle">
                      {label(gap.field)}
                    </span>
                    <span class="min-w-0 flex-1">
                      <span
                        :if={gap.kind == :differs and gap.ours not in [nil, ""]}
                        class="text-muted"
                      >
                        {Tagging.shown(gap.field, gap.ours)} →
                      </span>
                      {Tagging.shown(gap.field, gap.theirs) || gap.theirs}
                      <span class="text-xs text-muted">
                        · {Enum.map_join(gap.sources, " and ", &Suggestions.source_name/1)}
                      </span>
                    </span>
                  </label>
                </li>
              </ul>
            </.item_fold>
          </.artist_fold>
        </div>
        <input type="hidden" name="chosen[]" value="" />
        <div class="flex items-center gap-3">
          <.button id="fill-write" class="btn btn-primary" disabled={@releases == 0}>
            {ngettext("Write to 1 release", "Write to %{count} releases", @releases)}
          </.button>
          <span class="text-sm text-muted">
            {ngettext("1 field ticked", "%{count} fields ticked", MapSet.size(@chosen))}
          </span>
        </div>
      </form>
    </Layouts.app>
    """
  end

  defp label(:track_ids), do: "track IDs"
  defp label(field), do: Tagging.label(field)

  defp chosen_releases(chosen),
    do: chosen |> Enum.map(&(&1 |> String.split(":") |> hd())) |> Enum.uniq() |> length()

  @impl true
  def handle_event("choose", %{"chosen" => chosen}, socket),
    do: {:noreply, assign(socket, :chosen, MapSet.new(chosen, & &1) |> MapSet.delete(""))}

  def handle_event("fill", %{"chosen" => chosen}, socket) do
    fields =
      Map.new(
        Suggestions.fields() ++ Suggestions.track_fields() ++ [:track_ids],
        &{to_string(&1), &1}
      )

    wanted =
      chosen
      |> Enum.flat_map(fn key ->
        case String.split(key, ":") do
          [id, name] when is_map_key(fields, name) -> [{id, fields[name]}]
          _ -> []
        end
      end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    {:ok, count} = Suggestions.fill(socket.assigns.current_scope, wanted)

    {:noreply,
     socket
     |> put_flash(
       :info,
       ngettext("Writing tags to 1 Release.", "Writing tags to %{count} Releases.", count)
     )
     |> push_navigate(to: ~p"/metadata")}
  end
end
