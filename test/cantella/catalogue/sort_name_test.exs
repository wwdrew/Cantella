defmodule Cantella.Catalogue.SortNameTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures

  alias Cantella.Catalogue
  alias Cantella.Catalogue.{Artist, Release, SortName}
  alias Cantella.Repo

  defp artist!(name, sort_name \\ nil) do
    a = Repo.insert!(%Artist{name: name, name_key: String.downcase(name), sort_name: sort_name})

    Repo.insert!(%Release{
      title: "Album",
      artist_id: a.id,
      grouping_key: "k|#{name}|#{System.unique_integer([:positive])}"
    })

    a
  end

  defp listed(scope) do
    {:ok, %{entries: entries, letters: letters}} = Catalogue.browse_artists(scope)
    {Enum.map(entries, & &1.artist.name), letters}
  end

  test "The goes under the next word by default, or under T when asked" do
    admin = scope_fixture(:admin)
    artist!("The Cult")
    artist!("Beatles", "Beatles, The")
    artist!("Shihad")
    artist!("Tool")

    assert {["Beatles", "The Cult", "Shihad", "Tool"], letters} = listed(admin)
    assert Enum.map(letters, &elem(&1, 0)) == ["B", "C", "S", "T"]

    :ok = SortName.set_the_first(admin, true)
    refute is_nil(Cantella.Settings.get("artists_the_first"))

    assert {["Shihad", "Beatles", "The Cult", "Tool"], letters} = listed(admin)
    assert Enum.map(letters, &elem(&1, 0)) == ["S", "T"]
  end
end
