defmodule CantellaWeb.ArtworkComponents do
  @moduledoc "A Release's art as the Artwork finder sees it, for the Artwork page and Release pages."
  use CantellaWeb, :html

  alias Cantella.Artwork

  @labels %{
    "no_artwork" => "No artwork",
    "folder_only" => "Folder only",
    "embedded_only" => "Embedded only",
    "missing_from_some" => "Missing from some tracks",
    "disagrees" => "Art disagrees",
    "not_front" => "Cover not marked as front",
    "small" => "Small",
    "different_from_edition" => "Different from the edition",
    "kept" => "Kept"
  }

  @explanations %{
    "no_artwork" => "No folder image, and no file embeds a cover.",
    "folder_only" => "There's a folder image, but no file embeds a cover.",
    "embedded_only" => "Files embed a cover, but there's no folder image.",
    "missing_from_some" => "Some tracks or disc folders have no cover while others do.",
    "disagrees" => "The folder image and the embedded covers show different pictures.",
    "not_front" =>
      "An embedded picture isn't marked as the front cover, so some players won't show it.",
    "small" => "The largest copy of the cover is smaller than you'd like.",
    "different_from_edition" =>
      "Your cover shows another picture than your edition's front cover."
  }

  def label(rule), do: Map.fetch!(@labels, rule)
  def explanation(rule), do: Map.get(@explanations, rule)

  # Problems a Release's own images, or its edition's cover, can fix.
  @fixable ~w(folder_only embedded_only missing_from_some not_front disagrees)

  @doc "Whether there's a fix to offer: from the Release's own images, or its edition's cover."
  def fixable?(row) do
    edition? = row.check.edition != nil

    cond do
      # An Uncatalogued Release's album cover is only offered on its fix page.
      "no_artwork" in row.problems and uncatalogued?(row) -> false
      "no_artwork" in row.problems -> edition? or row.check.album_cover != nil
      Enum.any?(row.problems, &(&1 in @fixable)) -> true
      true -> edition? and row.warnings != []
    end
  end

  @doc "Whether that fix has one answer, so it can be approved with others."
  def one_answer?(row),
    do:
      fixable?(row) and row.problems != [] and "disagrees" not in row.problems and
        ("no_artwork" not in row.problems or row.check.edition != nil)

  defp uncatalogued?(row), do: row.release.uncatalogued_kind != nil

  defp fix_label(row) do
    cond do
      "disagrees" in row.problems -> "Pick the cover…"
      row.problems == [] -> "Compare with the edition…"
      "no_artwork" in row.problems and row.check.edition == nil -> "Consider the album's cover…"
      "no_artwork" in row.problems -> "Use the edition's cover…"
      true -> "Fix…"
    end
  end

  attr :id, :string, required: true
  attr :row, :map, required: true, doc: "a row from Artwork.list/1"
  attr :can_edit, :boolean, default: false
  attr :title, :boolean, default: true, doc: "whether to name the Release"
  attr :heading, :boolean, default: true, doc: "false when the page gives the Release its own"

  attr :selected, :any,
    default: nil,
    doc: "for bulk fixes: whether it's ticked, or nil for no box"

  def artwork_status(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "space-y-3 rounded-box border p-4",
        if(@row.problems != [], do: "border-warning/50", else: "border-base-300")
      ]}
    >
      <div class="flex flex-wrap items-start justify-between gap-2">
        <input
          :if={@can_edit and @selected != nil and one_answer?(@row)}
          id={"#{@id}-select"}
          type="checkbox"
          checked={@selected}
          phx-click="artwork-select"
          phx-value-id={@row.release.id}
          aria-label="Fix with others"
          class="checkbox checkbox-sm mt-1"
        />
        <div class="flex-1 space-y-1">
          <.link
            :if={@heading and @title}
            navigate={~p"/releases/#{@row.release.id}"}
            class="font-medium hover:underline"
          >
            {@row.release.title}
            <span :if={@row.release.artist} class="font-normal text-muted">
              · {@row.release.artist.name}
            </span>
          </.link>
          <p :if={@heading and !@title} class="font-medium">Artwork</p>
          <ul class="flex flex-wrap gap-1">
            <li
              :for={rule <- @row.problems}
              data-problem={rule}
              title={explanation(rule)}
              class="badge badge-warning badge-sm"
            >
              {label(rule)}
            </li>
            <li
              :for={rule <- @row.warnings}
              data-warning={rule}
              title={explanation(rule)}
              class="badge badge-ghost badge-sm"
            >
              {label(rule)} · {@row.check.largest}px
            </li>
            <li :if={@row.kept} class="badge badge-ghost badge-sm" data-kept>
              Kept as it is
            </li>
          </ul>
        </div>
        <div :if={@can_edit} class="flex gap-2">
          <.link
            :if={!@row.kept and fixable?(@row)}
            id={"#{@id}-fix"}
            navigate={~p"/releases/#{@row.release.id}?panel=cover"}
            class="btn btn-xs btn-primary"
          >
            {fix_label(@row)}
          </.link>
          <button
            :if={!@row.kept}
            id={"#{@id}-keep"}
            phx-click="artwork-keep"
            phx-value-id={@row.release.id}
            title="Your art is right as it is. Ask again only if it changes."
            class="btn btn-xs btn-ghost"
          >
            Keep mine
          </button>
          <button
            :if={@row.kept}
            id={"#{@id}-unkeep"}
            phx-click="artwork-unkeep"
            phx-value-id={@row.release.id}
            class="btn btn-xs btn-ghost"
          >
            Check it again
          </button>
        </div>
      </div>

      <div
        :for={folder <- @row.check.folders}
        class="flex flex-wrap items-start gap-4 text-xs"
        data-folder={folder["dir"]}
      >
        <p :if={length(@row.check.folders) > 1} class="w-full font-mono text-muted">
          {folder["dir"]}
        </p>
        <.picture
          :for={image <- folder["images"]}
          image={image}
          caption={image["name"]}
        />
        <.picture
          :for={image <- folder["embedded"]}
          image={image}
          caption={embedded_caption(image, folder["tracks"])}
        />
        <p
          :if={folder["images"] == [] and folder["embedded"] == []}
          class="self-center text-muted"
        >
          No cover in this folder.
        </p>
        <p
          :if={folder["bare"] > 0 and folder["embedded"] != []}
          class="self-center text-muted"
        >
          {ngettext("1 track has no cover", "%{count} tracks have no cover", folder["bare"])}
        </p>
      </div>
      <div :if={@row.check.edition} class="flex flex-wrap items-start gap-4 text-xs" data-edition>
        <.picture
          image={@row.check.edition}
          caption={Cantella.Artwork.Sources.name(@row.check.edition["source"])}
        />
      </div>
      <div
        :if={!@row.check.edition && @row.check.album_cover && !uncatalogued?(@row)}
        class="flex flex-wrap items-start gap-4 text-xs"
        data-album-cover
      >
        <.picture
          image={@row.check.album_cover}
          caption={Cantella.Artwork.Sources.name(@row.check.album_cover["source"])}
        />
      </div>
      <p
        :if={@can_edit && uncatalogued?(@row) && @row.check.album_cover}
        data-album-offer
        class="text-xs"
      >
        You can also
        <.link navigate={~p"/releases/#{@row.release.id}?panel=cover"} class="link">
          look at the album's usual cover
        </.link>
        for it, though yours is what it is.
      </p>
      <.extra_images
        :if={@can_edit and @row.check.extras != []}
        id={"#{@id}-extras"}
        row={@row}
      />
      <p
        :if={
          "no_artwork" in @row.problems and !@row.check.edition and !@row.check.album_cover and
            !uncatalogued?(@row)
        }
        data-no-source
        class="text-xs text-muted"
      >
        <%= if @row.check.edition_linked do %>
          Your edition has no front cover on the Cover Art Archive or Discogs.
        <% else %>
          Link an edition first: its cover can then be offered.
          <.link navigate={~p"/releases/#{@row.release.id}"} class="link">Open the Release</.link>
        <% end %>
      </p>
    </div>
    """
  end

  @doc "Whether there's anything wrong with this cover still to deal with."
  def artwork_attention?(nil), do: false
  def artwork_attention?(%{kept: true}), do: false
  def artwork_attention?(row), do: row.problems != [] or row.warnings != []

  @doc """
  What a Release page says about its cover, without the pictures (the
  cover chooser shows those): what's wrong, Keep mine, and extra images.
  """
  attr :row, :map, required: true
  attr :can_edit, :boolean, required: true

  def artwork_note(assigns) do
    ~H"""
    <div id="release-artwork" class="space-y-2">
      <div class="flex flex-wrap items-center gap-2">
        <ul class="flex flex-wrap gap-1">
          <li
            :for={rule <- @row.problems}
            data-problem={rule}
            title={explanation(rule)}
            class="badge badge-warning badge-sm"
          >
            {label(rule)}
          </li>
          <li
            :for={rule <- @row.warnings}
            data-warning={rule}
            title={explanation(rule)}
            class="badge badge-ghost badge-sm"
          >
            {label(rule)} · {@row.check.largest}px
          </li>
        </ul>
        <span :if={@row.kept} class="text-sm text-muted" data-kept>
          You've kept this cover as it is.
        </span>
        <button
          :if={@can_edit and not @row.kept and artwork_attention?(@row)}
          id="release-artwork-keep"
          phx-click="artwork-keep"
          phx-value-id={@row.release.id}
          title="Your art is right as it is. Ask again only if it changes."
          class="btn btn-xs btn-ghost border-base-300"
        >
          Keep mine
        </button>
        <button
          :if={@can_edit and @row.kept}
          id="release-artwork-unkeep"
          phx-click="artwork-unkeep"
          phx-value-id={@row.release.id}
          class="btn btn-xs btn-ghost border-base-300"
        >
          Check it again
        </button>
      </div>
      <.extra_images
        :if={@can_edit and @row.check.extras != []}
        id="release-artwork-extras"
        row={@row}
      />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true

  defp extra_images(assigns) do
    ~H"""
    <p data-extras class="text-xs">
      Your edition has {length(@row.check.extras)} more {ngettext(
        "image",
        "images",
        length(@row.check.extras)
      )} on the Cover Art Archive: {@row.check.extras
      |> Enum.map(&Path.rootname(&1["name"]))
      |> Enum.join(", ")}.
      <.link id={@id} navigate={~p"/releases/#{@row.release.id}/artwork?extras=1"} class="link">
        Add them…
      </.link>
    </p>
    """
  end

  attr :image, :map, required: true
  attr :caption, :string, required: true

  defp picture(assigns) do
    ~H"""
    <figure class="w-24 space-y-1" data-sha={@image["sha256"]}>
      <div class="aspect-square overflow-hidden rounded bg-base-300">
        <img
          src={~p"/artwork/#{@image["sha256"]}"}
          alt={@caption}
          loading="lazy"
          class="size-full object-contain"
        />
      </div>
      <figcaption class="leading-tight">
        <span class="block truncate font-medium" title={@caption}>{@caption}</span>
        <span :if={@image["width"]} class="text-muted">
          {@image["width"]}×{@image["height"]}
        </span>
      </figcaption>
    </figure>
    """
  end

  defp embedded_caption(image, tracks) do
    marked = if image["unmarked"] > 0, do: ", not front", else: ""
    "Embedded, #{image["count"]} of #{tracks}#{marked}"
  end

  @doc "Handles the Artwork events these components send, for any page."
  def handle_artwork_event("artwork-keep", %{"id" => id}, scope),
    do: result(Artwork.keep(scope, id), "Kept as it is.")

  def handle_artwork_event("artwork-unkeep", %{"id" => id}, scope),
    do: result(Artwork.unkeep(scope, id), "It'll be checked again.")

  defp result(:ok, message), do: {:info, message}
  defp result({:error, :unauthorized}, _), do: {:error, "You can't change artwork."}
  defp result(_, _), do: {:error, "That didn't work. Try again."}
end
