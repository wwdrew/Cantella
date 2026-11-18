defmodule Cantella.Acquisition.DirectIndexersTest do
  use Cantella.DataCase, async: true

  import Cantella.AcquisitionFixtures

  alias Cantella.Acquisition
  alias Cantella.Acquisition.Indexer

  setup do
    stub_acquisition()
    %{scope: Cantella.AccountsFixtures.scope_fixture(:admin)}
  end

  @attrs %{
    "kind" => "torznab",
    "name" => "Tracker",
    "url" => "http://torznab/",
    "api_path" => "api",
    "api_key" => "torznab-key"
  }

  test "a Torznab indexer is added once it answers, with what its caps say", %{scope: scope} do
    refute Acquisition.indexers?()

    assert {:error, changeset} =
             Acquisition.save_indexer(scope, %Indexer{}, %{@attrs | "api_key" => "nope"})

    assert {"Tracker Incorrect user credentials", _} = changeset.errors[:url]
    refute Acquisition.indexers?()

    {:ok, indexer} = Acquisition.save_indexer(scope, %Indexer{}, @attrs)

    assert {indexer.url, indexer.api_path, indexer.protocol, indexer.music_search} ==
             {"http://torznab", "/api", "torrent", true}

    assert indexer.categories == [3000, 3010, 3040]
    assert Acquisition.indexers?()

    # Blank keeps the saved key.
    {:ok, renamed} =
      Acquisition.save_indexer(scope, indexer, %{"name" => "Mine", "api_key" => ""})

    assert {renamed.name, renamed.api_key} == {"Mine", "torznab-key"}
  end

  test "it's searched without Prowlarr, and Prowlarr leaves it alone", %{scope: scope} do
    {:ok, indexer} = Acquisition.save_indexer(scope, %Indexer{}, @attrs)

    assert {:ok, %{results: [result], failed: []}} =
             Acquisition.search(scope, %{artist: "Leprous", album: "Pitfalls"})

    assert {result.title, result.indexer} == {"Leprous - Pitfalls (2019) [FLAC]", "Tracker"}

    connect_prowlarr(scope)
    :ok = Acquisition.sync_indexers()
    :ok = Acquisition.remove_prowlarr(scope)
    assert [%Indexer{id: id}] = Acquisition.indexers()
    assert id == indexer.id

    :ok = Acquisition.delete_indexer(scope, indexer)
    refute Acquisition.indexers?()
  end
end
