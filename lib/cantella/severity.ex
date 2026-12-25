defmodule Cantella.Severity do
  @moduledoc """
  How much a problem matters, in one scale used everywhere a problem is shown:

    * `:wrong`: what Cantella holds is probably wrong, or something is
      broken: a wrong link, a damaged file, a disc that differs from its rip
      log. It comes first: work built on it is wasted.
    * `:differs`: the right thing, but a detail is missing or differs: a
      catalogue number, a missing track, a cover that disagrees. Fix it, or
      acknowledge that it is fine.
    * `:note`: optional or cosmetic: no ReplayGain, no genre. Shown, never
      nagged about.

  The classification of every Needs you item is here, so no page has to
  decide for itself.
  """

  @levels [:wrong, :differs, :note]

  @typedoc "How much a problem matters, worst first."
  @type level :: :wrong | :differs | :note

  @typedoc "What a problem is, for a tooltip and a list of reasons."
  @type reason :: %{
          required(:kind) => atom(),
          required(:level) => level(),
          optional(any()) => any()
        }

  @typedoc "An album's state: its worst level, how much work it is, and why."
  @type state :: %{level: level(), work: number(), reasons: [reason()]}

  # How much work a problem is, for how strongly an album's border shows.
  @weights %{wrong: 3.0, differs: 1.5, note: 0.5}
  # The work at which the border is fully red.
  @full 6.0

  @doc """
  Whether a user wants borders on covers: their own choice, in Your settings,
  on unless they turn it off. Only the borders: what each album needs is
  still listed on its page.
  """
  @spec borders?(Cantella.Accounts.Scope.t()) :: boolean()
  def borders?(%Cantella.Accounts.Scope{user: user}),
    do: Cantella.Settings.get(borders_key(user), true) != false

  @doc "Turns a user's cover borders on or off."
  @spec set_borders(Cantella.Accounts.Scope.t(), boolean()) :: :ok
  def set_borders(%Cantella.Accounts.Scope{user: user}, on?) when is_boolean(on?),
    do: Cantella.Settings.put(borders_key(user), on?)

  defp borders_key(user), do: "cover_borders:#{user.id}"

  @doc "The levels, worst first."
  @spec levels() :: [level()]
  def levels, do: @levels

  @doc "A level's place from the worst (0)."
  @spec rank(level()) :: non_neg_integer() | nil
  def rank(level), do: Enum.find_index(@levels, &(&1 == level))

  @doc "The worst of some levels, or nil."
  @spec worst([level()]) :: level() | nil
  def worst([]), do: nil
  def worst(levels), do: Enum.min_by(levels, &rank/1)

  @doc "A level as shown."
  @spec label(level()) :: String.t()
  def label(:wrong), do: "Wrong"
  def label(:differs), do: "Differs"
  def label(:note), do: "Note"

  @doc "What a level means, in a sentence."
  @spec meaning(level()) :: String.t()
  def meaning(:wrong), do: "Probably wrong or broken. Settle these first."
  def meaning(:differs), do: "The right thing with a detail off. Fix it, or say it's fine."
  def meaning(:note), do: "Optional or cosmetic. Never urgent."

  @doc "How much work one problem of a level is."
  @spec weight(level()) :: float()
  def weight(level), do: Map.fetch!(@weights, level)

  # Needs you items, by the id of their row (without "attention-").
  @items %{
    # Broken or probably wrong
    "missing" => :wrong,
    "unreadable" => :wrong,
    "audio-changed" => :wrong,
    "damaged-audio" => :wrong,
    "misplaced" => :wrong,
    "rip-mismatches" => :wrong,
    "rip-disagreements" => :wrong,
    "musicbrainz-conflicts" => :wrong,
    "discogs-conflicts" => :wrong,
    "matches-wrong" => :wrong,
    "grouping" => :wrong,
    "duplicate-artists" => :wrong,
    "tag-conflicts" => :wrong,
    "scan-problems" => :wrong,
    "interrupted-renames" => :wrong,
    # A connection failing: nothing syncs until it's fixed.
    "musicbrainz-failing" => :wrong,
    "discogs-failing" => :wrong,
    "acoustid-failing" => :wrong,
    "lastfm-refused" => :wrong,
    "tidal-refused" => :wrong,
    "apple-music-refused" => :wrong,
    # The right thing with a detail off
    "suggested-values" => :differs,
    "matches-differs" => :differs,
    "musicbrainz-editions" => :differs,
    "discogs-editions" => :differs,
    "missing-tracks" => :differs,
    "artwork" => :differs,
    "acoustid-doubtful" => :differs,
    "locked-changed" => :differs,
    "rips" => :differs,
    "rips-unread" => :differs,
    "not-in-album" => :differs,
    "possible-moves" => :differs,
    "duplicates" => :differs,
    "no-snapshot" => :differs,
    "ready-to-write" => :differs,
    "unwritten" => :differs,
    # Optional or cosmetic
    "discogs-candidates" => :note,
    "replaygain-missing" => :note,
    "replaygain-outdated" => :note,
    "box-sets" => :note,
    "fill-empty" => :note,
    "uncatalogued-hints" => :note,
    "backup" => :note,
    "recycle-bin" => :note,
    "downloads" => :note,
    "copies" => :note
  }

  @doc "The level of a Needs you row, by its id (with or without \"attention-\")."
  @spec of_id(String.t()) :: level()
  def of_id("attention-" <> id), do: of_id(id)
  def of_id("upgraded-" <> _), do: :note
  def of_id(id), do: Map.get(@items, id, :differs)

  @doc "Every Needs you row's id and level."
  @spec items() :: %{String.t() => level()}
  def items, do: @items

  # What a suggested value would change.
  @identity ~w(album_artist album_artist_mbid release_mbid release_group_mbid
               discogs_release_id discogs_master_id compilation release_type)a
  @cosmetic ~w(genre language script release_status album_artist_sort original_date)a

  @doc """
  How much a suggested tag change matters: a change to what the album is
  (its artist, its release) is `:wrong` to get wrong, a detail such as a
  catalogue number or barcode `:differs`, and wording like genre a `:note`.
  """
  @spec field_level(atom()) :: level()
  def field_level(field) when field in @identity, do: :wrong
  def field_level(field) when field in @cosmetic, do: :note
  def field_level(_field), do: :differs

  @doc """
  The border for an album or artist: nil when nothing needs doing, otherwise
  a ring from yellow (a little to do) to red (a lot). Notes alone show none:
  they are optional, and a shelf of borders would nag.
  """
  @spec ring(%{level: level(), work: number()} | nil, non_neg_integer()) :: String.t() | nil
  def ring(state, gap \\ 0)
  def ring(nil, _gap), do: nil
  def ring(%{level: :note}, _gap), do: nil

  def ring(%{work: work}, gap) do
    hue = round(52 - 52 * min(work / @full, 1.0))

    "box-shadow: 0 0 0 #{gap}px transparent, 0 0 0 #{gap + 3}px hsl(#{hue} 90% 52%);"
  end

  @doc "A tooltip for a ring: how many things, worst first."
  @spec tip(state() | nil) :: String.t() | nil
  def tip(nil), do: nil

  def tip(%{reasons: reasons}) do
    shown = Enum.reject(reasons, &(&1.level == :note))
    n = length(shown)

    "#{n} #{if n == 1, do: "thing", else: "things"} to look at: " <>
      (shown |> Enum.take(3) |> Enum.map_join(", ", & &1.title)) <>
      if n > 3, do: " and more", else: ""
  end
end
