defmodule Cantella.DiscogsSplitCreditsTest do
  # The token is app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Ecto.Query
  import Cantella.DiscogsFixtures

  alias Cantella.Catalogue.{Artist, ArtistSplit, ArtistSplitMember, Release}
  alias Cantella.Discogs
  alias Cantella.Discogs.{Queries, Search}
  alias Cantella.Repo

  # "The Young Gods and Dälek": a credit of two artists, only one of whom
  # has an album of their own.
  setup do
    connect_discogs()

    artist = fn name ->
      Repo.insert!(%Artist{name: name, name_key: String.downcase(name)})
    end

    gods = artist.("The Young Gods")
    dalek = artist.("Dälek")
    credit = artist.("The Young Gods And Dälek")

    for a <- [gods, credit] do
      Repo.insert!(%Release{
        title: "Album of #{a.name}",
        artist_id: a.id,
        grouping_key: "k|#{a.name}"
      })
    end

    Repo.insert!(%ArtistSplit{artist_id: credit.id, status: :split, source: "musicbrainz"})

    for {member, position} <- Enum.with_index([gods, dalek]) do
      Repo.insert!(%ArtistSplitMember{
        split_id: credit.id,
        member_id: member.id,
        position: position
      })
    end

    %{gods: gods, dalek: dalek, credit: credit}
  end

  defp searched, do: Repo.all(from s in Search, select: s.artist_id)

  test "the artists in a split credit are searched for, and the credit isn't",
       %{gods: gods, dalek: dalek, credit: credit} do
    assert :ok = Discogs.perform(%{"task" => "sweep"})

    assert gods.id in searched()
    assert dalek.id in searched()
    refute credit.id in searched()
  end

  test "a credit searched for before it was split leaves the artists to connect",
       %{credit: credit} do
    Repo.insert!(%Search{artist_id: credit.id, query: credit.name})

    assert [] = Repo.all(Queries.waiting_query(:with_searching))
  end
end
