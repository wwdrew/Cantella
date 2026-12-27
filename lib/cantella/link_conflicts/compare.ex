defmodule Cantella.LinkConflicts.Compare do
  @moduledoc """
  Puts a Release's own details beside the two releases a link conflict is
  about (the one the tags or rip log name, and the one linked), so an
  Editor can see what is wrong and which to keep without leaving Cantella.
  """
  alias Cantella.Editions

  @type side :: %{
          link: Cantella.ExternalLink.t(),
          facts: map() | nil,
          agrees: [String.t()],
          disagrees: [String.t()],
          score: non_neg_integer() | nil
        }

  @fields [
    {"year", "Year"},
    {"label", "Label"},
    {"catalog_number", "Catalogue no."},
    {"barcode", "Barcode"},
    {"media", "Format"},
    {"country", "Country"},
    {"tracks", "Tracks"}
  ]

  @doc """
  The comparison of `ours` (from `Editions.ours/1`) with each side's link:
  `%{ours, tags, current, rows, tracklist, verdict}`. `current` is nil when
  nothing is linked.
  """
  @spec build(map(), Cantella.ExternalLink.t(), Cantella.ExternalLink.t() | nil) :: map()
  def build(ours, conflict, current) do
    tags = side(ours, conflict, disc_id: conflict.origin == :disc_id)
    linked = current && side(ours, current, [])

    %{
      ours: ours,
      tags: tags,
      current: linked,
      rows: rows(ours, tags, linked),
      tracklist: tracklist(ours, tags, linked),
      verdict: verdict(tags, linked),
      relation: relation(tags, linked),
      differences: differences(tags, linked)
    }
  end

  # Whether the two releases in dispute are the same album (two editions)
  # or different albums, by their titles and artists.
  defp relation(%{facts: %{} = a}, %{facts: %{} = b}) do
    cond do
      a["album"] in [nil, ""] or b["album"] in [nil, ""] ->
        :unknown

      key_of(a["album"]) != key_of(b["album"]) ->
        :different_albums

      a["album_artist"] && b["album_artist"] &&
          key_of(a["album_artist"]) != key_of(b["album_artist"]) ->
        :different_albums

      true ->
        :same_album
    end
  end

  defp relation(_tags, _linked), do: :unknown

  # What differs between the two releases themselves: `[{label, a, b}]`.
  defp differences(%{facts: %{} = a}, %{facts: %{} = b}) do
    pairs = [
      {"Year", a["date"] && String.slice(a["date"], 0, 4),
       b["date"] && String.slice(b["date"], 0, 4)},
      {"Label", a["label"], b["label"]},
      {"Catalogue no.", a["catalog_number"], b["catalog_number"]},
      {"Barcode", a["barcode"], b["barcode"]},
      {"Format", a["media"], b["media"]},
      {"Country", a["country"], b["country"]},
      {"Tracks", count(a), count(b)}
    ]

    for {label, x, y} <- pairs,
        x not in [nil, ""],
        y not in [nil, ""],
        to_string(x) != to_string(y),
        do: {label, to_string(x), to_string(y)}
  end

  defp differences(_tags, _linked), do: []

  defp count(facts),
    do: facts["tracks"] |> List.wrap() |> length() |> then(&if(&1 == 0, do: nil, else: &1))

  @doc "One linked release's details compared with `ours`: the side of a comparison."
  @spec check(map(), Cantella.ExternalLink.t()) :: side()
  def check(ours, link), do: side(ours, link, [])

  defp side(ours, link, opts) do
    facts = link.details["facts"]

    base = %{link: link, facts: facts, agrees: [], disagrees: [], score: nil}

    if is_map(facts) do
      compared = Editions.compare(candidate(facts, opts), ours)

      %{
        base
        | agrees: compared.agrees,
          disagrees: compared.disagrees,
          score: Editions.score(compared)
      }
    else
      base
    end
  end

  defp candidate(facts, opts) do
    tracks = facts["tracks"] || []

    %{
      barcodes: List.wrap(facts["barcode"]),
      catnos: List.wrap(facts["catalog_numbers"] || facts["catalog_number"]),
      labels: List.wrap(facts["label"]),
      country: facts["country"],
      formats: List.wrap(facts["media"]),
      year: year(facts["date"]),
      tracks: if(tracks == [], do: nil, else: length(tracks)),
      tracklist: tracks,
      disc_id: if(opts[:disc_id], do: :exact)
    }
  end

  defp year(nil), do: nil

  defp year(date) do
    case Integer.parse(String.slice(date, 0, 4)) do
      {year, _} -> year
      :error -> nil
    end
  end

  ## The table

  defp rows(ours, tags, linked) do
    detail_rows =
      for {field, label} <- @fields do
        %{
          label: label,
          ours: shown(field, ours_value(ours, field)),
          tags: cell(field, tags),
          current: linked && cell(field, linked)
        }
      end

    [
      %{
        label: "Album",
        ours: ours.title,
        tags: name_cell(tags, "album", ours.title),
        current: linked && name_cell(linked, "album", ours.title)
      },
      %{
        label: "Artist",
        ours: ours.artist,
        tags: name_cell(tags, "album_artist", ours.artist),
        current: linked && name_cell(linked, "album_artist", ours.artist)
      }
      | detail_rows
    ]
    |> Enum.reject(&(&1.ours in [nil, ""] and &1.tags.value == nil and blank_cell?(&1.current)))
  end

  defp blank_cell?(nil), do: true
  defp blank_cell?(%{value: value}), do: value == nil

  defp ours_value(ours, "year"), do: ours.year
  defp ours_value(ours, "label"), do: ours.label
  defp ours_value(ours, "catalog_number"), do: ours.catalog_number
  defp ours_value(ours, "barcode"), do: ours.barcode
  defp ours_value(ours, "media"), do: ours.media
  defp ours_value(ours, "country"), do: ours.country
  defp ours_value(ours, "tracks"), do: ours.tracks

  defp shown(_field, nil), do: nil
  defp shown(_field, value), do: to_string(value)

  defp cell(field, %{facts: nil}), do: %{value: nil, status: :unknown, field: field}

  defp cell(field, side) do
    value =
      case field do
        "year" ->
          side.facts["date"]

        "tracks" ->
          (side.facts["tracks"] || []) |> length() |> then(&if(&1 == 0, do: nil, else: &1))

        other ->
          side.facts[other]
      end

    %{value: shown(field, value), status: status(field, side), field: field}
  end

  defp status(field, side) do
    cond do
      field in side.agrees -> :agree
      field in side.disagrees -> :disagree
      true -> :unknown
    end
  end

  defp name_cell(%{facts: nil}, _key, _ours), do: %{value: nil, status: :unknown}

  defp name_cell(side, key, ours) do
    value = side.facts[key]

    status =
      cond do
        value in [nil, ""] or ours in [nil, ""] -> :unknown
        key_of(value) == key_of(ours) -> :agree
        true -> :disagree
      end

    %{value: value, status: status}
  end

  defp key_of(text), do: text |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}]/u, "")

  ## Track by track

  # Every place on any side, with each side's title and length there.
  defp tracklist(ours, tags, linked) do
    places =
      (Enum.map(ours.tracklist, &{&1.disc || 1, &1.number}) ++
         places(tags) ++ if(linked, do: places(linked), else: []))
      |> Enum.uniq()
      |> Enum.sort()

    mine = Map.new(ours.tracklist, &{{&1.disc || 1, &1.number}, {&1.title, &1.duration_ms}})

    for place <- places do
      %{
        place: place,
        ours: mine[place],
        tags: at(tags, place),
        current: linked && at(linked, place)
      }
    end
  end

  defp places(%{facts: nil}), do: []

  defp places(%{facts: facts}),
    do: for(t <- facts["tracks"] || [], do: {t["disc"] || 1, t["number"]})

  defp at(%{facts: nil}, _place), do: nil

  defp at(%{facts: facts}, place) do
    Enum.find_value(facts["tracks"] || [], fn t ->
      if {t["disc"] || 1, t["number"]} == place, do: {t["title"], t["duration_ms"]}
    end)
  end

  ## In words

  @margin 15

  defp verdict(%{facts: nil}, _linked), do: %{kind: :unknown, favours: nil}
  defp verdict(_tags, nil), do: %{kind: :only, favours: :tags}
  defp verdict(_tags, %{facts: nil}), do: %{kind: :unknown, favours: nil}

  defp verdict(tags, linked) do
    case {tags.score, linked.score} do
      {nil, nil} -> %{kind: :unknown, favours: nil}
      {a, nil} when is_integer(a) -> %{kind: :clear, favours: :tags}
      {nil, b} when is_integer(b) -> %{kind: :clear, favours: :current}
      {a, b} when a - b >= @margin -> %{kind: :clear, favours: :tags}
      {a, b} when b - a >= @margin -> %{kind: :clear, favours: :current}
      _ -> %{kind: :close, favours: nil}
    end
  end

  @doc "What each field name means, for sentences."
  @spec field_name(String.t()) :: String.t()
  def field_name("year"), do: "year"
  def field_name("catalog_number"), do: "catalogue number"
  def field_name("media"), do: "format"
  def field_name("ripped"), do: "being a download, when you have a rip log of a disc"
  def field_name("tracks"), do: "track count"
  def field_name("tracklist"), do: "track titles"
  def field_name("lengths"), do: "track lengths"
  def field_name(other), do: other
end
