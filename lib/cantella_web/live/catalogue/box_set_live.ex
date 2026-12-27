defmodule CantellaWeb.Catalogue.BoxSetLive do
  @moduledoc "One box set and the albums in it."
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents
  import CantellaWeb.TaggingComponents, only: [tag_preview: 1]

  alias Cantella.{Authorization, BoxSets, Catalogue}
  alias Cantella.BoxSets.Numbers

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    scope = socket.assigns.current_scope

    case BoxSets.get(scope, id) do
      {:ok, box} ->
        {:ok,
         socket
         |> assign(can_edit: Authorization.can?(scope, :edit_library))
         |> load(box)}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That box set isn't there.")
         |> push_navigate(to: ~p"/box-sets")}
    end
  end

  defp load(socket, box) do
    {:ok, %{entries: releases}} =
      Catalogue.list_releases(socket.assigns.current_scope,
        ids: Enum.map(box.releases, & &1.id),
        per_page: 500
      )

    assign(socket,
      page_title: box.name,
      box: box,
      releases: releases,
      offers: if(box.external_id, do: [], else: BoxSets.offers(box)),
      missing: BoxSets.missing(box),
      numbers: Numbers.for_box(box),
      tag_plan: tag_plan(socket, box),
      previewing: false
    )
  end

  defp tag_plan(%{assigns: %{can_edit: true, current_scope: scope}}, box) do
    case BoxSets.tag_plan(scope, box) do
      {:ok, plan} -> plan
      {:error, _} -> nil
    end
  end

  defp tag_plan(_socket, _box), do: nil

  @impl true
  def handle_event("link", %{"url" => url}, socket),
    do: matched(socket, &BoxSets.link(&1, &2, url), "Matched.")

  def handle_event("unlink", _params, socket),
    do: matched(socket, &BoxSets.unlink/2, "No longer matched.")

  def handle_event("numbers-confirm", params, socket) do
    %{current_scope: scope, box: box} = socket.assigns

    case Numbers.confirm(scope, box, Map.get(params, "numbers", %{})) do
      :ok ->
        {:noreply,
         socket |> put_flash(:info, "Those catalogue numbers are confirmed.") |> load(box)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "That couldn't be done.")}
    end
  end

  def handle_event("numbers-forget", _params, socket) do
    %{current_scope: scope, box: box} = socket.assigns

    case Numbers.forget(scope, box) do
      :ok ->
        {:noreply, socket |> put_flash(:info, "Those are to be checked again.") |> load(box)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "That couldn't be done.")}
    end
  end

  def handle_event("preview-tags", _params, socket),
    do: {:noreply, assign(socket, previewing: true)}

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, previewing: false)}

  def handle_event("write", _params, %{assigns: %{tag_plan: %{} = plan}} = socket) do
    %{current_scope: scope, box: box} = socket.assigns

    case BoxSets.write_tags(scope, box, plan) do
      {:ok, _change} ->
        message =
          case length(plan.files) do
            0 -> "Kept: those files can't be written yet."
            n -> ngettext("Writing 1 file.", "Writing %{count} files.", n)
          end

        {:noreply, socket |> put_flash(:info, message) |> load(box)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "That couldn't be done.")}
    end
  end

  def handle_event("remove", _params, socket) do
    case BoxSets.remove(socket.assigns.current_scope, socket.assigns.box) do
      :ok ->
        {:noreply,
         socket
         |> put_flash(:info, "No longer a box set. The albums are unchanged.")
         |> push_navigate(to: ~p"/box-sets")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "That couldn't be done.")}
    end
  end

  defp matched(socket, change, done) do
    scope = socket.assigns.current_scope

    case change.(scope, socket.assigns.box) do
      :ok ->
        {:ok, box} = BoxSets.get(scope, socket.assigns.box.id)
        {:noreply, socket |> put_flash(:info, done) |> load(box)}

      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, message)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "That couldn't be done.")}
    end
  end

  defp artists(box) do
    box.releases
    |> Enum.map(& &1.artist)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(&String.downcase(&1.name))
  end

  defp named(box),
    do: "the Grouping “#{box.name}” and each album's own confirmed catalogue number"

  defp number_source(:confirmed), do: "confirmed"
  defp number_source(:tags), do: "from its tags"
  defp number_source(:musicbrainz), do: "from its own MusicBrainz release"
  defp number_source(:discogs), do: "from its own Discogs release"
  defp number_source(nil), do: "none known"

  defp source_url(%{source: "discogs", id: id}), do: "https://www.discogs.com/release/#{id}"
  defp source_url(%{source: "musicbrainz", id: id}), do: "https://musicbrainz.org/release/#{id}"

  defp source_name(source), do: Cantella.Editions.source_name(source)

  defp title_of(releases, id), do: Enum.find_value(releases, &(&1.id == id && &1.title))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Box set" icon="hero-archive-box">
        {@box.name}
        <:meta>
          <.link
            :for={artist <- artists(@box)}
            navigate={~p"/artists/#{artist.id}"}
            class="link link-hover"
            data-artist={artist.id}
          >
            {artist.name}
          </.link>
          <span>
            {if @box.catalog_number, do: "· #{@box.catalog_number}"} · {ngettext(
              "1 album",
              "%{count} albums",
              length(@releases)
            )}
          </span>
        </:meta>
        <:actions>
          <.link navigate={~p"/box-sets"} class="btn btn-sm btn-ghost">All box sets</.link>
          <button
            :if={@can_edit}
            id="box-remove"
            phx-click="remove"
            data-confirm="Ungroup this box set? The albums and files stay as they are."
            class="btn btn-sm btn-ghost"
          >
            Not a box set
          </button>
        </:actions>
      </.header>
      <p class="mb-4 truncate font-mono text-xs text-faint">{@box.folder}</p>

      <section id="box-match" class="panel mb-4 space-y-2 text-sm">
        <%= if @box.external_id do %>
          <div class="flex flex-wrap items-center gap-2">
            <span>
              Matched to
              <.link
                href={source_url(%{source: @box.source, id: @box.external_id})}
                target="_blank"
                class="link"
              >
                {@box.facts["album"]} on {source_name(@box.source)}
              </.link>
            </span>
            <span class="text-muted">
              {Enum.map_join(~w(label catalog_number date), " · ", &(@box.facts[&1] || "—"))}
            </span>
            <button :if={@can_edit} id="box-unlink" phx-click="unlink" class="btn btn-xs btn-ghost">
              Unmatch
            </button>
          </div>
        <% else %>
          <p class="font-semibold">Which release is this box?</p>
          <p class="text-muted">
            Match it once, as a whole. Its albums stop asking to be linked one by one, and Cantella
            checks it for missing albums and tracks.
          </p>
          <div :for={{offer, i} <- Enum.with_index(@offers)} class="flex flex-wrap items-center gap-2">
            <.link href={source_url(offer)} target="_blank" class="link">
              The {source_name(offer.source)} release {ngettext(
                "1 album's files name",
                "%{count} albums' files name",
                offer.albums
              )}
            </.link>
            <button
              :if={@can_edit}
              id={"box-offer-#{i}"}
              phx-click="link"
              phx-value-url={source_url(offer)}
              class="btn btn-xs btn-primary"
            >
              That's the box
            </button>
          </div>
          <form :if={@can_edit} id="box-link" phx-submit="link" class="join">
            <input
              type="url"
              name="url"
              required
              placeholder="Paste the box's Discogs or MusicBrainz release link"
              class="input input-sm join-item w-96"
              autocomplete="off"
            />
            <button class="btn btn-sm join-item">Match</button>
          </form>
        <% end %>
      </section>

      <section id="box-numbers" class="panel mb-4 space-y-2 text-sm">
        <p class="font-semibold">
          Catalogue numbers
          <span
            :if={Enum.any?(@numbers, &(not &1.confirmed?))}
            id="box-numbers-check"
            class="badge badge-warning badge-sm ml-1"
          >
            To check
          </span>
        </p>
        <p class="text-muted">
          {if @box.catalog_number, do: "The box is #{@box.catalog_number}, named in its folder. "}Each
          album has a number of its own, named in its folder and written to its files. Leave one blank
          if the album has none.
        </p>
        <form id="box-numbers-form" phx-submit="numbers-confirm" class="space-y-1">
          <div
            :for={n <- @numbers}
            id={"box-number-#{n.release.id}"}
            class="flex flex-wrap items-center gap-2"
          >
            <span class="w-72 truncate">{n.release.title}</span>
            <input
              type="text"
              name={"numbers[#{n.release.id}]"}
              value={n.number}
              disabled={not @can_edit}
              placeholder="no number"
              class="input input-sm w-56"
              autocomplete="off"
            />
            <span class="text-xs text-muted">{number_source(n.source)}</span>
          </div>
          <div :if={@can_edit} class="flex gap-2 pt-1">
            <button id="box-numbers-confirm" class="btn btn-sm btn-primary">
              These are right
            </button>
            <button
              :if={Enum.any?(@numbers, & &1.confirmed?)}
              id="box-numbers-forget"
              type="button"
              phx-click="numbers-forget"
              class="btn btn-sm btn-ghost"
            >
              Undo confirming
            </button>
          </div>
        </form>
      </section>

      <section :if={@can_edit} id="box-tags" class="panel mb-4 space-y-2 text-sm">
        <p class="font-semibold">Name the box in the files</p>
        <%= cond do %>
          <% @tag_plan == nil -> %>
            <p class="text-muted">
              Nothing to write: the files already give {named(@box)}.
            </p>
          <% @previewing -> %>
            <.tag_preview plan={@tag_plan} />
          <% true -> %>
            <p class="text-muted">
              Write {named(@box)} into the tags, so other players and apps see these albums belong
              together. Album titles and disc numbers stay as they are.
            </p>
            <button id="box-preview-tags" phx-click="preview-tags" class="btn btn-sm btn-primary">
              See what would change
            </button>
        <% end %>
      </section>

      <section :if={@missing != []} id="box-missing" class="alert alert-warning mb-4 block text-sm">
        <p class="font-semibold">Missing from this box</p>
        <ul class="mt-1 list-disc pl-5">
          <li :for={m <- @missing}>
            <span :if={m.release_id}>{title_of(@releases, m.release_id)}: </span>{m.title}
          </li>
        </ul>
      </section>
      <.cover_grid id="box-albums">
        <.release_card
          :for={release <- @releases}
          release={release}
          released={@box.facts["date"]}
        />
      </.cover_grid>
    </Layouts.app>
    """
  end
end
