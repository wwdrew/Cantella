defmodule Cantella.Catalogue.Collaborations do
  @moduledoc """
  Collaboration credits (#177): an Artist such as "Korn & The Dust
  Brothers", made by a track credited to both, split into the artists in
  it. The credit keeps its name on its tracks; each artist in it lists the
  track as one they appear on, and the credit isn't listed as an artist.

  Decided in order: the files' own separate-artists tags (Picard's
  `ARTISTS`); then MusicBrainz, asked whether the whole credit is an
  artist (Simon & Garfunkel stays whole) and, if not, whether every part
  is one. Anything else is left for an Editor to split by hand. Nothing is
  written to files.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Discogs, MusicBrainz, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue
  alias Cantella.Catalogue.{Artist, ArtistSplit, ArtistSplitMember, Release, Track}
  alias Cantella.Library.AudioFile

  # What joins artists in a credit.
  @joins ~r/\s+(?:&|and|\+|feat\.?|featuring|ft\.?|with|x|vs\.?|versus)\s+|\s*,\s+/i

  # Where the files' tags list each artist on its own.
  @artists_tags ["artists", "txxx:artists", "----:com.apple.itunes:artists"]

  @doc "The parts a credit's name joins, or nil when it joins nothing."
  def parts(name) do
    case name |> String.split(@joins, trim: true) |> Enum.map(&String.trim/1) do
      [_one] -> nil
      parts -> Enum.reject(parts, &(&1 == ""))
    end
  end

  ## Deciding

  @doc "Queues deciding about every credited Artist whose name joins others."
  def queue_due do
    if candidates() != [],
      do: MusicBrainz.queue(%{"task" => "collaborations"}, "Splitting collaboration credits", 3)

    :ok
  end

  # Artists credited on a track or Release, whose names join others, with
  # nothing decided yet.
  defp candidates do
    Repo.all(
      from a in Artist,
        as: :a,
        left_join: s in ArtistSplit,
        on: s.artist_id == a.id,
        where: is_nil(s.artist_id),
        where:
          exists(from t in Track, where: t.artist_id == parent_as(:a).id) or
            exists(from r in Release, where: r.artist_id == parent_as(:a).id),
        select: a
    )
    |> Enum.filter(&parts(&1.name))
  end

  @doc false
  # Decides each candidate, one at a time through MusicBrainz's pacing.
  def decide_all do
    Enum.reduce_while(candidates(), :ok, fn artist, :ok ->
      case decide(artist) do
        {:error, _} = error -> {:halt, error}
        _decided -> {:cont, :ok}
      end
    end)
  end

  @doc false
  def decide(%Artist{} = artist) do
    case from_tags(artist) do
      [_, _ | _] = names ->
        split!(artist, names, "tags", nil)

      _none ->
        if MusicBrainz.configured?(), do: ask_musicbrainz(artist), else: :ok
    end
  end

  # The separate artists the files of this credit's tracks list, when they
  # list more than one.
  defp from_tags(artist) do
    Repo.all(
      from f in AudioFile,
        join: t in Track,
        on: f.track_id == t.id,
        where: t.artist_id == ^artist.id and is_nil(f.missing_since),
        select: f.tags
    )
    |> Enum.map(fn tags ->
      Enum.find_value(tags || %{}, [], fn {key, values} ->
        if String.downcase(key) in @artists_tags, do: List.wrap(values)
      end)
    end)
    |> Enum.max_by(&length/1, fn -> [] end)
  end

  defp ask_musicbrainz(artist) do
    parts = parts(artist.name)

    with {:ok, false} <- known?(artist.name),
         {:ok, known} <- all_known?(parts) do
      if known,
        do: split!(artist, parts, "musicbrainz", nil),
        else: decided!(artist, :unsure, "musicbrainz", parts, nil)
    else
      {:ok, true} -> decided!(artist, :whole, "musicbrainz", [], nil)
      error -> error
    end
  end

  defp all_known?(parts) do
    Enum.reduce_while(parts, {:ok, true}, fn part, {:ok, true} ->
      case known?(part) do
        {:ok, true} -> {:cont, {:ok, true}}
        {:ok, false} -> {:halt, {:ok, false}}
        error -> {:halt, error}
      end
    end)
  end

  # Whether MusicBrainz has an artist by exactly this name.
  defp known?(name) do
    query = ~s(artist:"#{String.replace(name, ~s("), ~s(\\"))}")

    case MusicBrainz.get("/artist", query: query, limit: 10) do
      {:ok, %{"artists" => found}} ->
        key = Discogs.name_key(name)
        {:ok, Enum.any?(found, &(Discogs.name_key(&1["name"]) == key))}

      {:error, :not_found} ->
        {:ok, false}

      error ->
        error
    end
  end

  ## By hand

  @doc "Splits an Artist into the artists named, by hand."
  def split(%Scope{} = scope, artist_id, names) do
    names = names |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) |> Enum.uniq()

    with :ok <- Authorization.authorize(scope, :edit_library),
         true <- length(names) >= 2 || {:error, :too_few},
         %Artist{} = artist <- Repo.get(Artist, artist_id) || {:error, :not_found} do
      split!(artist, names, "user", scope.user.id)
    end
  end

  @doc "Keeps an Artist whole: it's one artist, whatever its name joins."
  def unsplit(%Scope{} = scope, artist_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Artist{} = artist <- Repo.get(Artist, artist_id) || {:error, :not_found} do
      decided!(artist, :whole, "user", [], scope.user.id)
    end
  end

  defp split!(artist, names, source, user_id) do
    Repo.transact(fn ->
      decided!(artist, :split, source, names, user_id)
      Repo.delete_all(from m in ArtistSplitMember, where: m.split_id == ^artist.id)

      names
      |> Enum.map(&Catalogue.artist_named!/1)
      |> Enum.reject(&(&1.id == artist.id))
      |> Enum.uniq_by(& &1.id)
      |> Enum.with_index()
      |> Enum.each(fn {member, i} ->
        Repo.insert!(%ArtistSplitMember{split_id: artist.id, member_id: member.id, position: i})
      end)

      {:ok, artist}
    end)

    changed()
  end

  defp decided!(artist, status, source, parts, user_id) do
    Repo.insert!(
      %ArtistSplit{
        artist_id: artist.id,
        status: status,
        source: source,
        parts: parts,
        user_id: user_id
      },
      on_conflict: {:replace, [:status, :source, :parts, :user_id, :updated_at]},
      conflict_target: :artist_id
    )

    if status != :split,
      do: Repo.delete_all(from m in ArtistSplitMember, where: m.split_id == ^artist.id)

    changed()
  end

  defp changed do
    Phoenix.PubSub.broadcast(Cantella.PubSub, "release_groups", {:release_groups, :changed})
    :ok
  end

  ## Reading

  @doc "An Artist's split, with its artists in order, or nil."
  def split_of(artist_id) do
    Repo.one(
      from s in ArtistSplit,
        where: s.artist_id == ^artist_id,
        preload: [split_members: :member]
    )
  end

  @doc "The split credits an Artist is one of the artists in."
  def credits_of(artist_id) do
    Repo.all(
      from a in Artist,
        join: m in ArtistSplitMember,
        on: m.split_id == a.id,
        join: s in ArtistSplit,
        on: s.artist_id == a.id and s.status == :split,
        where: m.member_id == ^artist_id,
        order_by: a.name
    )
  end
end
