defmodule CantellaWeb.CatalogueComponents do
  @moduledoc "Covers, release cards and other pieces shared by the catalogue pages."
  use CantellaWeb, :html

  attr :hash, :string, default: nil, doc: "the Release's artwork hash"
  attr :src, :string, default: nil, doc: "a remote cover URL when there is no hash yet"
  attr :alt, :string, required: true
  attr :class, :any, default: nil
  attr :file_types, :list, default: [], doc: "a Release's file types, shown as badges"
  attr :media, :list, default: [], doc: "Discogs collection media, shown beside the file types"
  attr :linked, :list, default: [], doc: "the sources it's linked to, marked top right"
  attr :dimmed, :boolean, default: false, doc: "grey out when not held"

  attr :state, :map,
    default: nil,
    doc: "`Severity.Releases` state: a border from yellow to red when there is work to do"

  @doc """
  A square cover: local artwork, a remote thumb, or a placeholder. Bottom
  right clusters what's held — collection media on the right, file types
  to their left.
  """
  def cover(assigns) do
    ~H"""
    <div
      class={["relative aspect-square overflow-hidden rounded-box bg-base-300", @class]}
      style={Cantella.Severity.ring(@state)}
      title={Cantella.Severity.tip(@state)}
    >
      <img
        :if={@hash}
        src={~p"/artwork/#{@hash}"}
        alt={@alt}
        loading="lazy"
        class={["size-full object-cover", @dimmed && "opacity-40 grayscale"]}
      />
      <img
        :if={!@hash && @src}
        src={@src}
        alt={@alt}
        loading="lazy"
        referrerpolicy="no-referrer"
        class={["size-full object-cover", @dimmed && "opacity-40 grayscale"]}
      />
      <div
        :if={!@hash && !@src}
        class="grid size-full place-items-center text-base-content/30"
      >
        <.icon name="hero-musical-note" class="size-1/3" />
      </div>
      <.cover_held file_types={@file_types} media={@media} />
      <.source_marks sources={@linked} />
    </div>
    """
  end

  attr :file_types, :list, default: []
  attr :media, :list, default: []

  # Bottom right: collection media on the right, file types to their left —
  # what's on your shelf and what's in the library, read as one cluster.
  defp cover_held(assigns) do
    ~H"""
    <div
      :if={@file_types != [] or @media != []}
      class="absolute inset-x-1.5 bottom-1.5 z-10 flex flex-row-reverse flex-wrap-reverse items-center gap-1"
    >
      <.media_icons media={@media} />
      <.file_type_badges types={@file_types} />
    </div>
    """
  end

  attr :sources, :list, required: true
  attr :class, :any, default: "absolute top-1.5 right-1.5"
  attr :columns, :boolean, default: false, doc: "keep each source's place, as in a list"

  @doc """
  Which catalogues something is linked to (#169): a record for Discogs,
  "MB" for MusicBrainz. At a cover's top right unless placed otherwise.
  """
  def source_marks(assigns) do
    ~H"""
    <ul :if={@sources != [] or @columns} class={["source-marks flex gap-1", @class]}>
      <li
        :for={source <- if(@columns, do: ~w(discogs musicbrainz), else: @sources)}
        data-source={source in @sources && source}
        aria-hidden={source not in @sources && "true"}
        title={source in @sources && "Linked to #{Cantella.Editions.source_name(source)}"}
        class={[
          "grid size-5 place-items-center rounded-full bg-black/55 text-white shadow ring-1 ring-white/25 backdrop-blur-md",
          source not in @sources && "invisible"
        ]}
      >
        <svg :if={source == "discogs"} viewBox="0 0 20 20" class="size-3.5" aria-hidden="true">
          <circle cx="10" cy="10" r="8.5" fill="none" stroke="currentColor" stroke-width="1.6" />
          <circle
            cx="10"
            cy="10"
            r="5"
            fill="none"
            stroke="currentColor"
            stroke-width="1"
            opacity=".6"
          />
          <circle cx="10" cy="10" r="1.6" fill="currentColor" />
        </svg>
        <span :if={source == "musicbrainz"} class="text-[8px] font-bold leading-none tracking-tight">
          MB
        </span>
        <span class="sr-only">{Cantella.Editions.source_name(source)}</span>
      </li>
    </ul>
    """
  end

  attr :types, :list, required: true

  # Growing leftwards from the media icons, then wrapping upwards.
  defp file_type_badges(assigns) do
    ~H"""
    <ul :if={@types != []} class="file-types flex flex-row-reverse flex-wrap-reverse gap-1">
      <li
        :for={type <- @types}
        data-format={type.format}
        class={[
          "rounded px-1.5 py-0.5 text-[10px] font-semibold leading-none tracking-wide text-white",
          "ring-1 ring-white/25 backdrop-blur-md [text-shadow:0_1px_2px_rgb(0_0_0/0.7)]",
          badge_colour(type)
        ]}
      >
        {CantellaWeb.Format.file_type(type)}
      </li>
    </ul>
    """
  end

  # By family (#169): lossless, lossy, or lossless above CD quality.
  defp badge_colour(type) do
    cond do
      !type.lossless -> "bg-(--color-lossy)/55"
      Cantella.Library.FileType.cd_quality?(type) -> "bg-(--color-lossless)/55"
      true -> "bg-(--color-hires)/60"
    end
  end

  attr :discogs, :string, default: nil, doc: "its Discogs page, when linked"
  attr :musicbrainz, :string, default: nil, doc: "its MusicBrainz page, when linked"
  attr :class, :any, default: nil

  @doc """
  Where something's linked (#169): Discogs and MusicBrainz as icons, in
  colour with a tick when linked (opening its page there), greyed out when
  not.
  """
  def source_icons(assigns) do
    ~H"""
    <div class={["source-icons flex items-center gap-2", @class]}>
      <.source_icon
        id="source-discogs"
        name="Discogs"
        url={@discogs}
        class="bg-neutral-900 text-white ring-white/20"
      >
        <svg viewBox="0 0 20 20" class="size-6" aria-hidden="true">
          <circle cx="10" cy="10" r="8.5" fill="none" stroke="currentColor" stroke-width="1.6" />
          <circle
            cx="10"
            cy="10"
            r="5.2"
            fill="none"
            stroke="currentColor"
            stroke-width=".9"
            opacity=".6"
          />
          <circle cx="10" cy="10" r="1.8" fill="currentColor" />
        </svg>
      </.source_icon>
      <.source_icon
        id="source-musicbrainz"
        name="MusicBrainz"
        url={@musicbrainz}
        class="bg-linear-to-br from-[#ba478f] to-[#eb743b] text-white ring-white/20"
      >
        <span class="text-[11px] font-black tracking-tight">MB</span>
      </.source_icon>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :url, :string, default: nil
  attr :class, :any, required: true
  slot :inner_block, required: true

  defp source_icon(assigns) do
    ~H"""
    <a
      :if={@url}
      id={@id}
      href={@url}
      target="_blank"
      rel="noopener"
      data-linked
      title={"Linked to #{@name}: open it there"}
      class={[
        "relative grid size-10 place-items-center rounded-full shadow-lg ring-1 transition hover:scale-105",
        @class
      ]}
    >
      {render_slot(@inner_block)}
      <span class="absolute -right-0.5 -bottom-0.5 grid size-4 place-items-center rounded-full bg-success text-success-content ring-2 ring-base-200">
        <.icon name="hero-check-micro" class="size-3" />
      </span>
      <span class="sr-only">Linked to {@name}</span>
    </a>
    <span
      :if={!@url}
      id={@id}
      title={"Not linked to #{@name}"}
      class={[
        "relative grid size-10 place-items-center rounded-full opacity-35 ring-1 grayscale",
        @class
      ]}
    >
      {render_slot(@inner_block)}
      <span class="sr-only">Not linked to {@name}</span>
    </span>
    """
  end

  attr :media, :list,
    required: true,
    doc: "Discogs format names: \"CD\", \"Vinyl\", \"Cassette\"…"

  attr :class, :any, default: nil

  @doc """
  How you own something on the shelf (#169): an icon for each kind of
  media in your Discogs collection — CD, vinyl, tape, download, or a disc
  for anything else — each titled with what it is.
  """
  def media_icons(assigns) do
    kinds =
      assigns.media
      # Discogs's names for a package, not a medium.
      |> Enum.reject(&(String.downcase(&1) in ["all media", "box set"]))
      |> Enum.map(&media_kind/1)
      |> Enum.uniq()

    assigns = assign(assigns, :kinds, kinds)

    ~H"""
    <ul :if={@kinds != []} class={["media-icons flex gap-1", @class]}>
      <li
        :for={{kind, label} <- @kinds}
        data-media={kind}
        title={"In your collection: #{label}"}
        class="grid size-6 place-items-center rounded-full bg-black/60 text-white shadow ring-1 ring-white/25 backdrop-blur-md"
      >
        <svg :if={kind == :vinyl} viewBox="0 0 20 20" class="size-4" aria-hidden="true">
          <circle cx="10" cy="10" r="8.5" fill="currentColor" opacity=".9" />
          <circle cx="10" cy="10" r="6.5" fill="none" stroke="black" stroke-width=".5" opacity=".5" />
          <circle cx="10" cy="10" r="4.8" fill="none" stroke="black" stroke-width=".5" opacity=".5" />
          <circle cx="10" cy="10" r="2.6" fill="var(--color-primary)" />
          <circle cx="10" cy="10" r=".7" fill="black" />
        </svg>
        <svg :if={kind == :cd} viewBox="0 0 20 20" class="size-4" aria-hidden="true">
          <circle cx="10" cy="10" r="8.5" fill="none" stroke="currentColor" stroke-width="1.5" />
          <path
            d="M10 3.5a6.5 6.5 0 0 1 6.5 6.5"
            fill="none"
            stroke="currentColor"
            stroke-width="1"
            opacity=".6"
          />
          <circle cx="10" cy="10" r="2.2" fill="none" stroke="currentColor" stroke-width="1.5" />
        </svg>
        <svg :if={kind == :tape} viewBox="0 0 20 20" class="size-4" aria-hidden="true">
          <rect
            x="2"
            y="4.5"
            width="16"
            height="11"
            rx="1.5"
            fill="none"
            stroke="currentColor"
            stroke-width="1.5"
          />
          <circle cx="7" cy="9.5" r="1.8" fill="none" stroke="currentColor" stroke-width="1.2" />
          <circle cx="13" cy="9.5" r="1.8" fill="none" stroke="currentColor" stroke-width="1.2" />
          <path d="M5.5 15.5 7 13h6l1.5 2.5" fill="none" stroke="currentColor" stroke-width="1.2" />
        </svg>
        <.icon :if={kind == :download} name="hero-arrow-down-tray-mini" class="size-3.5" />
        <.icon :if={kind == :other} name="hero-square-3-stack-3d-mini" class="size-3.5" />
        <span class="sr-only">{label}</span>
      </li>
    </ul>
    """
  end

  defp media_kind(media) do
    case String.downcase(media) do
      m when m in ["cd", "cdr", "hybrid", "sacd", "minidisc"] -> {:cd, "CD"}
      m when m in ["vinyl", "lathe cut", "shellac", "flexi-disc"] -> {:vinyl, "Vinyl"}
      m when m in ["cassette", "microcassette", "8-track cartridge", "dat"] -> {:tape, "Tape"}
      m when m in ["download", "file"] -> {:download, "Download"}
      _ -> {:other, media}
    end
  end

  attr :name, :string, required: true
  attr :hash, :string, default: nil, doc: "a cover's artwork hash, used as the portrait"
  attr :score, :map, default: nil, doc: "`%{owned, total}` studio albums, drawn as a ring"
  attr :count, :integer, default: nil, doc: "a badge, such as how many albums"
  attr :class, :any, default: "size-32"
  attr :text, :any, default: "text-4xl"

  attr :state, :map,
    default: nil,
    doc: "`Severity.Releases.artists/1` state: a border when there is work"

  @doc """
  An artist as a round portrait (#169): their latest cover, or their
  initials on a colour of their own. A ring round it shows how many of
  their studio albums you hold.
  """
  def artist_portrait(assigns) do
    ~H"""
    <div class={["relative shrink-0", @class]}>
      <svg :if={@score} viewBox="0 0 120 120" class="absolute -inset-1.5 -rotate-90 overflow-visible">
        <circle cx="60" cy="60" r="58" class="fill-none stroke-base-300" stroke-width="3" />
        <circle
          cx="60"
          cy="60"
          r="58"
          pathLength="100"
          class="animate-draw fill-none stroke-primary"
          stroke-width="3"
          stroke-linecap="round"
          stroke-dasharray="100"
          stroke-dashoffset={100 - round(@score.owned / max(@score.total, 1) * 100)}
        />
      </svg>
      <div
        class="cover-lift relative grid size-full place-items-center overflow-hidden rounded-full shadow-lg ring-1 ring-white/10"
        style={
          [
            !@hash && "background: #{portrait_colour(@name)};",
            Cantella.Severity.ring(@state, if(@score, do: 6, else: 0))
          ]
          |> Enum.filter(& &1)
          |> Enum.join(" ")
        }
        title={Cantella.Severity.tip(@state)}
      >
        <img
          :if={@hash}
          src={~p"/artwork/#{@hash}"}
          alt={@name}
          loading="lazy"
          class="size-full scale-110 object-cover"
        />
        <span
          :if={!@hash}
          class={[
            "font-semibold tracking-tight text-white/90 [text-shadow:0_1px_3px_rgb(0_0_0/0.4)]",
            @text
          ]}
        >
          {initials(@name)}
        </span>
      </div>
      <span
        :if={(@count || 0) > 1}
        class="absolute right-1 bottom-1 grid min-w-6 place-items-center rounded-full border border-base-100 bg-base-300 px-1.5 text-[11px] font-semibold tabular-nums shadow"
      >
        {@count}
      </span>
    </div>
    """
  end

  @doc "An artist's initials: \"Red Hot Chili Peppers\" is \"RH\"."
  def initials(name) do
    name
    |> String.split(~r/\s+/, trim: true)
    |> Enum.reject(&(&1 in ["The", "the", "&", "and"]))
    |> Enum.take(2)
    |> Enum.map_join(&String.first/1)
    |> String.upcase()
  end

  # A colour of the artist's own, the same every time.
  defp portrait_colour(name) do
    hue = :erlang.phash2(name, 360)

    "linear-gradient(135deg, oklch(52% 0.13 #{hue}), oklch(34% 0.11 #{rem(hue + 40, 360)}))"
  end

  attr :release, :map, required: true
  attr :show_artist, :boolean, default: true
  attr :media, :list, default: [], doc: "Discogs collection media for the cover"
  attr :states, :map, default: %{}, doc: "`Severity.Releases.states/1`"

  attr :released, :string,
    default: nil,
    doc: "This copy's own release date, when the tags give only the original year"

  def release_card(assigns) do
    ~H"""
    <.link navigate={~p"/releases/#{@release.id}"} class="group block min-w-0">
      <.cover
        hash={@release.artwork_hash}
        alt={@release.title}
        file_types={@release.file_types}
        media={@media}
        linked={@release.linked}
        state={@states[@release.id]}
        class="cover-lift"
      />
      <p class="mt-2 truncate text-sm font-medium group-hover:underline">{@release.title}</p>
      <p class="truncate text-xs text-muted">
        <span :if={@show_artist}>{artist_name(@release.artist)}</span>
        <span :if={@show_artist && (@released || @release.year)}>·</span>
        <span :if={@released}>{@released}</span>
        <span :if={@released && @release.year && !String.starts_with?(@released, "#{@release.year}")}>
          · orig. {@release.year}
        </span>
        <span :if={!@released && @release.year}>{@release.year}</span>
      </p>
    </.link>
    """
  end

  attr :entry, :map, required: true, doc: "`%{group, releases}`, releases earliest first"
  attr :show_artist, :boolean, default: true
  attr :states, :map, default: %{}, doc: "`Severity.Releases.states/1`"

  @doc """
  A Release Group in a grid: its one Release as a plain card, or, with
  several editions, one cover that opens to list them.
  """
  def release_group_card(%{entry: %{releases: []}} = assigns) do
    ~H"""
    <%!-- Listed in Discography only: nothing held to show. --%>
    """
  end

  def release_group_card(%{entry: %{releases: [release]}} = assigns) do
    assigns = assign(assigns, :release, release)

    ~H"""
    <.release_card release={@release} show_artist={@show_artist} states={@states} />
    """
  end

  def release_group_card(assigns) do
    releases = assigns.entry.releases
    first = hd(releases)

    assigns =
      assign(assigns,
        first: first,
        id: "group-#{first.release_group_id}",
        hash: Enum.find_value(releases, & &1.artwork_hash),
        types:
          releases
          |> Enum.flat_map(& &1.file_types)
          |> Enum.uniq_by(&CantellaWeb.Format.file_type/1),
        path: ~p"/albums/#{first.release_group_id}",
        state: Cantella.Severity.Releases.merge(for r <- releases, do: assigns.states[r.id])
      )

    ~H"""
    <.link
      id={@id}
      navigate={@path}
      class="group block min-w-0"
      data-editions={length(@entry.releases)}
    >
      <div class="relative">
        <.cover
          hash={@hash}
          alt={@first.title}
          file_types={@types}
          linked={@entry.releases |> Enum.flat_map(& &1.linked) |> Enum.uniq() |> Enum.sort()}
          state={@state}
          class="cover-lift"
        />
        <span class="badge badge-sm badge-neutral absolute left-1.5 top-1.5">
          {length(@entry.releases)} editions
        </span>
      </div>
      <p class="mt-2 truncate text-sm font-medium group-hover:underline">{@first.title}</p>
      <p class="truncate text-xs text-muted">
        <span :if={@show_artist}>{artist_name(@first.artist)}</span>
        <span :if={@show_artist && @first.year}>·</span>
        <span :if={@first.year}>{@first.year}</span>
      </p>
    </.link>
    """
  end

  @doc ~S"""
  What tells an edition apart, as one line: "2010 · CD · Indie Recordings
  INDIE045CD · NO". Falls back to the title when nothing else is known.
  """
  def edition_line(release) do
    label = [release.label, release.catalog_number] |> Enum.reject(&is_nil/1) |> Enum.join(" ")

    [release.year, release.media, label, release.country]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> case do
      [] -> release.title
      parts -> Enum.join(parts, " · ")
    end
  end

  attr :release, :map, required: true
  attr :artist_id, :string, required: true, doc: "the Artist page this appearance is on"

  @doc """
  A compact "appears on" row: small cover, album title, and the tracks
  this Artist is on — for compilations and other guest credits.
  """
  def appearance_card(assigns) do
    ~H"""
    <div
      id={"appears-on-#{@release.id}"}
      class="flex gap-4 rounded-box border border-base-300/70 bg-base-200/30 p-3 transition-colors hover:border-base-content/25 hover:bg-base-200/60"
    >
      <.link navigate={~p"/releases/#{@release.id}"} class="shrink-0">
        <.cover
          hash={@release.artwork_hash}
          alt={@release.title}
          class="size-20 cover-lift sm:size-24"
        />
      </.link>
      <div class="min-w-0 flex-1 space-y-1.5">
        <div>
          <.link
            navigate={~p"/releases/#{@release.id}"}
            class="block truncate text-sm font-medium hover:underline"
          >
            {@release.title}
          </.link>
          <p class="truncate text-xs text-muted">
            <span>{artist_name(@release.artist)}</span>
            <span :if={@release.year}>· {@release.year}</span>
          </p>
        </div>
        <ul class="space-y-0.5 text-sm">
          <li
            :for={track <- @release.tracks}
            id={"appears-on-track-#{track.id}"}
            class="flex gap-2"
          >
            <span class="w-7 shrink-0 text-right tabular-nums text-faint">
              {appearance_track_place(track)}
            </span>
            <span class="min-w-0 truncate">
              {track.title}
              <span
                :if={track.artist && track.artist_id != @artist_id}
                class="text-muted"
              >
                · {track.artist.name}
              </span>
            </span>
          </li>
        </ul>
      </div>
    </div>
    """
  end

  defp appearance_track_place(%{disc_number: disc, track_number: n})
       when disc > 1 and is_integer(n),
       do: "#{disc}-#{n}"

  defp appearance_track_place(%{track_number: n}) when is_integer(n), do: "#{n}."
  defp appearance_track_place(_), do: "—"

  attr :id, :string, required: true
  slot :inner_block, required: true

  def cover_grid(assigns) do
    ~H"""
    <div id={@id} class="grid grid-cols-2 gap-4 sm:grid-cols-3 md:grid-cols-4 xl:grid-cols-6">
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :page, :integer, required: true
  attr :total_pages, :integer, required: true
  attr :path, :any, required: true, doc: "fn page -> path"

  def pagination(assigns) do
    ~H"""
    <nav :if={@total_pages > 1} id="pagination" class="flex items-center justify-between text-sm">
      <.link :if={@page > 1} id="prev-page" patch={@path.(@page - 1)} class="btn btn-sm">
        Previous
      </.link>
      <span class="mx-auto text-subtle">Page {@page} of {@total_pages}</span>
      <.link :if={@page < @total_pages} id="next-page" patch={@path.(@page + 1)} class="btn btn-sm">
        Next
      </.link>
    </nav>
    """
  end

  def artist_name(nil), do: "Unknown artist"
  def artist_name(artist), do: artist.name

  @doc "The `page` query param as a positive integer."
  def page_param(params) do
    case Integer.parse(params["page"] || "1") do
      {n, ""} when n > 0 -> n
      _ -> 1
    end
  end
end
