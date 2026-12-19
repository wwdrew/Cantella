defmodule CantellaWeb.Catalogue.DuplicateArtistsLive do
  @moduledoc """
  Artists that look like one Artist made twice (the same name, one with a
  MusicBrainz ID and one without). Pick which to keep and the rest are
  folded into it, or say they're different Artists.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents
  import CantellaWeb.WorklistComponents

  alias Cantella.Catalogue.ArtistMerge

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Merge duplicate artists") |> init() |> load()}
  end

  defp load(socket), do: assign(socket, :groups, ArtistMerge.review())

  @impl true
  def handle_event("merge", %{"key" => key, "keep" => keep}, socket) do
    case ArtistMerge.merge_group(socket.assigns.current_scope, key, keep) do
      :ok -> {:noreply, socket |> put_flash(:info, "Merged into one artist.") |> load()}
      {:error, _} -> {:noreply, socket |> put_flash(:error, "That's already changed.") |> load()}
    end
  end

  def handle_event("merge", %{"key" => _}, socket),
    do: {:noreply, put_flash(socket, :error, "Pick which one to keep first.")}

  def handle_event("different", %{"key" => key}, socket) do
    case ArtistMerge.not_duplicates(socket.assigns.current_scope, key) do
      :ok -> {:noreply, socket |> put_flash(:info, "Marked as different artists.") |> load()}
      {:error, _} -> {:noreply, put_flash(socket, :error, "You can't change that.")}
    end
  end

  defp rows(group), do: group.artists

  # Why they were told apart, in a sentence.
  defp why_split(rows) do
    linked = Enum.count(rows, & &1.artist.musicbrainz_id)

    cond do
      linked == 0 -> "None of them is linked to MusicBrainz."
      linked == length(rows) -> "Each is linked to MusicBrainz, to a different artist ID."
      true -> "#{linked} of them is linked to MusicBrainz and the rest are not."
    end
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(
        assigns,
        :folds,
        Enum.map(assigns.groups, &%{key: &1.key, name: &1.name, rows: rows(&1), group: &1})
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:duplicates} />
      <.header eyebrow="Manage" icon="hero-tag">{@page_title}</.header>

      <.help_panel
        id="duplicates-help"
        steps={[
          "Click a name to open it.",
          "Each line is one entry for that artist, with how many releases it holds. Tick the one to keep: the one linked to MusicBrainz is usually right.",
          "Press \"Merge into the one I ticked\" to combine them. If they really are different artists with the same name, press \"These are different artists\"."
        ]}
      >
        Sometimes Cantella ends up with the same artist twice, so their albums are split across two
        entries and some seem to be missing. Merging puts all the albums under one entry. Your music
        files aren't touched.
      </.help_panel>

      <.empty :if={@groups == []} id="duplicates-empty">
        No duplicate artists. <.link navigate={~p"/artists"} class="link">Back to Artists</.link>
      </.empty>

      <div id="duplicate-artists" class="space-y-2">
        <.artist_fold
          :for={fold <- @folds}
          id={"duplicates-artist-#{:erlang.phash2(fold.key)}"}
          group={fold}
          open={@open}
          keep
        >
          <:summary :let={fold}>
            {length(fold.rows)} entries · {Enum.sum(Enum.map(fold.rows, & &1.releases))} releases between them
          </:summary>
          <form
            id={"duplicates-form-#{:erlang.phash2(fold.key)}"}
            phx-submit="merge"
            class="space-y-3"
          >
            <input type="hidden" name="key" value={fold.key} />
            <div id={"duplicates-why-#{:erlang.phash2(fold.key)}"} class="space-y-1 text-sm">
              <p class="font-semibold">What's wrong</p>
              <p>
                “{fold.name}” is in your library {length(fold.rows)} times, so their albums are
                split between the entries below. {why_split(fold.rows)}
              </p>
              <p class="font-semibold">Your options</p>
            </div>
            <label
              :for={{row, i} <- Enum.with_index(fold.rows)}
              class="flex cursor-pointer items-start gap-3 rounded-box border border-base-200 p-3"
            >
              <input
                type="radio"
                name="keep"
                value={row.artist.id}
                checked={i == 0}
                class="radio radio-sm mt-1"
              />
              <span class="min-w-0 text-sm">
                <span class="font-medium">{row.artist.name}</span>
                <span :if={row.artist.musicbrainz_id} class="badge badge-xs badge-success ml-2">
                  Linked to MusicBrainz
                </span>
                <span :if={!row.artist.musicbrainz_id} class="badge badge-xs ml-2">
                  Not linked
                </span>
                <span class="block text-muted">
                  {ngettext("1 release", "%{count} releases", row.releases)}: {row.titles
                  |> Enum.take(6)
                  |> Enum.join(", ")}{if row.releases > 6, do: ", …"}
                </span>
              </span>
            </label>
            <div class="flex flex-wrap gap-2">
              <button class="btn btn-sm btn-primary">Merge into the one I ticked</button>
              <button
                type="button"
                phx-click="different"
                phx-value-key={fold.key}
                class="btn btn-sm btn-ghost"
              >
                These are different artists
              </button>
            </div>
            <p class="text-sm text-muted">
              Merge: every album moves under the entry you ticked and the others disappear. Your
              music files aren't touched. These are different artists: they are left alone and this
              stops being flagged.
            </p>
          </form>
        </.artist_fold>
      </div>
    </Layouts.app>
    """
  end
end
