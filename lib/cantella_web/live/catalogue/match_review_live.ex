defmodule CantellaWeb.Catalogue.MatchReviewLive do
  @moduledoc """
  Matches worth a second look: albums linked to a MusicBrainz release whose
  details disagree with the album's own. Each says why, can look for a
  release that fits better, and can switch to it, with an undo. Nothing
  here touches a file.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents
  import CantellaWeb.WorklistComponents

  alias Cantella.{Editions, MatchReview, MusicBrainz}
  alias Cantella.LinkConflicts.Compare

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: MusicBrainz.subscribe()

    {:ok,
     socket
     |> assign(
       page_title: "Matches worth a second look",
       confirming: nil,
       id_preview: nil,
       reload_pending?: false
     )
     |> load()}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope

    assign(socket,
      rows: MatchReview.list(scope),
      switched: MatchReview.switched(scope),
      reload_pending?: false
    )
  end

  @impl true
  def handle_event("look", %{"id" => id}, socket) do
    MatchReview.look_for_better(socket.assigns.current_scope, id)
    {:noreply, load(socket)}
  end

  def handle_event("look-all", _params, socket) do
    case MatchReview.look_for_better(socket.assigns.current_scope, :all) do
      {:ok, 0} ->
        {:noreply, put_flash(socket, :info, "Every one of these has been looked at already.")}

      {:ok, count} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Looking for better matches for #{count}. They appear as they come in."
         )
         |> load()}

      _ ->
        {:noreply, put_flash(socket, :error, "Only Editors can do this.")}
    end
  end

  def handle_event("ask-switch", %{"id" => id}, socket),
    do: {:noreply, assign(socket, :confirming, id)}

  def handle_event("cancel-switch", _params, socket),
    do: {:noreply, assign(socket, :confirming, nil)}

  def handle_event("switch", %{"id" => id}, socket) do
    case MatchReview.switch(socket.assigns.current_scope, id) do
      {:ok, _link} ->
        {:noreply,
         socket
         |> assign(:confirming, nil)
         |> put_flash(:info, "Switched. You can put it back below.")
         |> load()}

      _ ->
        {:noreply,
         socket |> assign(:confirming, nil) |> put_flash(:error, "That didn't work.") |> load()}
    end
  end

  def handle_event("switch-link", %{"release" => id, "url" => url}, socket) do
    case MatchReview.switch_to_link(socket.assigns.current_scope, id, url) do
      {:ok, _link} ->
        {:noreply, socket |> put_flash(:info, "Switched. You can put it back below.") |> load()}

      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, message)}

      _ ->
        {:noreply, put_flash(socket, :error, "That didn't work.")}
    end
  end

  def handle_event("id-preview", %{"id" => release_id}, socket) do
    case MatchReview.id_preview(socket.assigns.current_scope, release_id) do
      {:ok, preview} ->
        {:noreply, assign(socket, :id_preview, Map.put(preview, :release_id, release_id))}

      _ ->
        {:noreply, put_flash(socket, :error, "That couldn't be worked out.")}
    end
  end

  def handle_event("id-cancel", _params, socket),
    do: {:noreply, assign(socket, :id_preview, nil)}

  def handle_event("id-write", %{"id" => release_id}, socket) do
    case MatchReview.write_id(socket.assigns.current_scope, release_id) do
      {:ok, _change} ->
        {:noreply,
         socket
         |> assign(:id_preview, nil)
         |> put_flash(:info, "Writing the tags. You can undo it from the tag changes.")}

      _ ->
        {:noreply, put_flash(socket, :error, "That couldn't be written.")}
    end
  end

  def handle_event("put-back", %{"id" => id}, socket) do
    case MatchReview.put_back(socket.assigns.current_scope, id) do
      :ok -> {:noreply, socket |> put_flash(:info, "Put back.") |> load()}
      _ -> {:noreply, socket |> put_flash(:error, "That can't be put back now.") |> load()}
    end
  end

  def handle_event("fine", %{"id" => id}, socket) do
    kinds =
      for row <- socket.assigns.rows, row.link.id == id, reason <- row.reasons, do: reason.kind

    MatchReview.mark_fine(socket.assigns.current_scope, id, kinds)
    {:noreply, socket |> put_flash(:info, "Left as it is.") |> load()}
  end

  # Searches finish in bursts, so the list is rebuilt once for a run of them.
  @impl true
  def handle_info({:musicbrainz, :changed}, %{assigns: %{reload_pending?: true}} = socket),
    do: {:noreply, socket}

  def handle_info({:musicbrainz, :changed}, socket) do
    Process.send_after(self(), :reload, 1_500)
    {:noreply, assign(socket, :reload_pending?, true)}
  end

  def handle_info(:reload, socket), do: {:noreply, load(socket)}

  defp summary(rows) do
    rows
    |> Enum.flat_map(fn row -> row.reasons |> Enum.map(& &1.kind) |> Enum.uniq() end)
    |> Enum.frequencies()
    |> Enum.sort_by(fn {_kind, n} -> -n end)
  end

  @field_names %{
    "disc_id" => "the disc ID",
    "disc_layout" => "the disc layout",
    "recordings" => "the recordings",
    "barcode" => "barcode",
    "label" => "label",
    "country" => "country"
  }

  defp field(name), do: @field_names[name] || Compare.field_name(name)

  defp list_fields(fields), do: Enum.map_join(fields, ", ", &field/1)

  defp score_text(nil), do: nil
  defp score_text(score), do: "#{score}% match"

  defp what(candidate) do
    [
      candidate.year,
      candidate.country,
      Enum.join(candidate.formats, " + "),
      Enum.join(candidate.labels, ", "),
      Enum.join(candidate.catnos, ", ")
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:matches} />
      <.header eyebrow="Manage" icon="hero-magnifying-glass">{@page_title}</.header>

      <.help_panel
        id="matches-help"
        steps={[
          "Each album here is linked to a MusicBrainz release that disagrees with it somewhere. The box says where.",
          "Press \"Look for a better match\" and Cantella searches MusicBrainz again without linking anything.",
          "If something fits better it is shown. Switch to it, or press \"This is fine\" to leave the album alone."
        ]}
      >
        Cantella and your files' own tags sometimes link an album to the wrong pressing. Switching a
        match changes Cantella's records only: none of your files are touched, and you can put any
        switch back.
      </.help_panel>

      <section :if={@rows != []} id="matches-summary" class="panel space-y-2">
        <p class="font-medium">
          {length(@rows)} to look at: {Enum.count(@rows, &(&1.level == :error))} possible wrong matches, {Enum.count(
            @rows,
            &(&1.level == :warning)
          )} warnings
        </p>
        <ul class="list-disc pl-5 text-sm text-muted">
          <li :for={{kind, n} <- summary(@rows)}>{n} · {MatchReview.kind_name(kind)}</li>
        </ul>
        <button
          :if={Enum.any?(@rows, &(&1.fix == :match and &1.state == :idle))}
          id="look-all"
          type="button"
          phx-click="look-all"
          class="btn btn-sm btn-primary"
        >
          Look for better matches for all {Enum.count(
            @rows,
            &(&1.fix == :match and &1.state == :idle)
          )}
        </button>
        <p class="text-xs text-muted">
          This only searches. MusicBrainz is asked at its own pace, so a long list takes a while.
        </p>
      </section>

      <p :if={@rows == []} id="matches-empty" class="text-sm text-muted">
        Nothing looks wrong: every album's link agrees with its own details.
      </p>

      <ul id="matches" class="space-y-2">
        <li :for={row <- @rows} id={"match-#{row.release.id}"} class="panel space-y-3">
          <p>
            <span
              id={"level-#{row.release.id}"}
              class={[
                "badge badge-sm",
                if(row.level == :error, do: "badge-error", else: "badge-warning")
              ]}
            >
              {if row.level == :error, do: "Wrong match?", else: "Warning"}
            </span>
            <.link navigate={~p"/releases/#{row.release.id}"} class="link font-medium">
              {row.release.title}
            </.link>
            <span :if={row.release.artist} class="text-sm text-muted">
              by {row.release.artist.name}
            </span>
          </p>

          <p class="text-sm">
            Linked to
            <a
              href={"https://musicbrainz.org/release/#{row.link.external_id}"}
              target="_blank"
              rel="noopener"
              class="link"
            >
              “{row.link.name || row.link.external_id}”
            </a>
            <span :if={score_text(row.score)} class="text-muted">· {score_text(row.score)}</span>
          </p>

          <ul class="list-disc pl-5 text-sm">
            <li :for={reason <- row.reasons} id={"reason-#{row.release.id}-#{reason.kind}"}>
              {reason.text}
            </li>
          </ul>
          <p class="text-xs text-muted">{row.origin}</p>

          <p :if={row.fix == :tags} id={"tags-#{row.release.id}"} class="text-sm">
            The link looks right; only a detail differs. Check what is printed on your disc. If your
            tag is wrong, fix it in
            <.link navigate={~p"/releases/suggestions"} class="link">Suggestions</.link>
            or on the album's page. If MusicBrainz is the one that's off, acknowledge it.
          </p>

          <p
            :if={row.fix == :match and row.state == :looking}
            id={"looking-#{row.release.id}"}
            class="text-sm text-muted"
          >
            Looking on MusicBrainz…
          </p>

          <div
            :if={row.fix == :match and row.state == :looked and row.better == []}
            id={"nothing-#{row.release.id}"}
          >
            <p class="text-sm text-muted">
              MusicBrainz has nothing that fits this album better than the link in place.
            </p>
          </div>

          <ul :if={row.better != []} class="space-y-2">
            <li
              :for={c <- row.better}
              id={"better-#{c.id}"}
              class="rounded border border-base-300 p-3 space-y-1"
            >
              <p class="text-sm font-medium">Fits better: “{c.title}”</p>
              <p class="text-xs text-muted">{what(c)}</p>
              <p class="text-xs">
                {Editions.score(c)}% match · agrees on {list_fields(c.agrees)}
                <span :if={c.disagrees != []}>· differs on {list_fields(c.disagrees)}</span>
              </p>
              <div :if={@confirming != c.id} class="flex flex-wrap gap-2">
                <button
                  id={"ask-switch-#{c.id}"}
                  type="button"
                  phx-click="ask-switch"
                  phx-value-id={c.id}
                  class="btn btn-sm btn-primary"
                >
                  Switch to this one
                </button>
              </div>
              <div
                :if={@confirming == c.id}
                id={"confirm-#{c.id}"}
                class="flex flex-wrap items-center gap-2"
              >
                <span class="text-sm">
                  Link “{row.release.title}” to this release instead? Your files aren't changed,
                  and you can put it back.
                </span>
                <button
                  id={"switch-#{c.id}"}
                  type="button"
                  phx-click="switch"
                  phx-value-id={c.id}
                  class="btn btn-sm btn-primary"
                >
                  Yes, switch
                </button>
                <button type="button" phx-click="cancel-switch" class="btn btn-sm">Cancel</button>
              </div>
            </li>
          </ul>

          <form
            id={"link-form-#{row.release.id}"}
            phx-submit="switch-link"
            class="join flex flex-wrap"
          >
            <input type="hidden" name="release" value={row.release.id} />
            <input
              type="url"
              name="url"
              required
              placeholder="Or paste the right MusicBrainz release link"
              class="input input-sm join-item w-96"
              autocomplete="off"
            />
            <button class="btn btn-sm join-item">Use this link</button>
          </form>

          <div class="flex flex-wrap gap-2">
            <button
              :if={row.fix == :match and row.state != :looking}
              id={"look-#{row.release.id}"}
              type="button"
              phx-click="look"
              phx-value-id={row.release.id}
              class="btn btn-sm"
            >
              {if row.state == :looked, do: "Look again", else: "Look for a better match"}
            </button>
            <button
              id={"fine-#{row.release.id}"}
              type="button"
              phx-click="fine"
              phx-value-id={row.link.id}
              class="btn btn-sm"
            >
              {if row.level == :error, do: "This is fine", else: "Acknowledge"}
            </button>
          </div>
        </li>
      </ul>

      <section :if={@switched != []} id="switched" class="panel space-y-2">
        <p class="font-medium">Switched by you</p>
        <ul class="space-y-2 text-sm">
          <li
            :for={s <- @switched}
            id={"switched-#{s.old.id}"}
            class="flex flex-wrap items-center gap-2"
          >
            <span>
              “{s.release.title}”: now “{s.new.name || s.new.external_id}”, was “{s.old.name ||
                s.old.external_id}”
            </span>
            <button
              id={"put-back-#{s.old.id}"}
              type="button"
              phx-click="put-back"
              phx-value-id={s.old.id}
              class="btn btn-xs"
            >
              Put it back
            </button>
            <button
              :if={!match?(%{release_id: id} when id == s.release.id, @id_preview)}
              id={"id-preview-#{s.old.id}"}
              type="button"
              phx-click="id-preview"
              phx-value-id={s.release.id}
              class="btn btn-xs"
            >
              Write this release's ID into the files…
            </button>
            <span
              :if={match?(%{release_id: id} when id == s.release.id, @id_preview)}
              id={"id-confirm-#{s.old.id}"}
              class="flex flex-wrap items-center gap-2"
            >
              <span :if={@id_preview.files == 0}>The files already carry this ID.</span>
              <span :if={@id_preview.files > 0}>
                Set the MusicBrainz album ID to {@id_preview.id} on {ngettext(
                  "1 file",
                  "%{count} files",
                  @id_preview.files
                )}?
                <span :if={@id_preview.unwritable > 0}>
                  {@id_preview.unwritable} can't be written yet.
                </span>
              </span>
              <button
                :if={@id_preview.files > 0}
                id={"id-write-#{s.old.id}"}
                type="button"
                phx-click="id-write"
                phx-value-id={s.release.id}
                class="btn btn-xs btn-primary"
              >
                Yes, write it
              </button>
              <button type="button" phx-click="id-cancel" class="btn btn-xs">Cancel</button>
            </span>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
