defmodule Cantella.MusicBrainz.FactsTest do
  use ExUnit.Case, async: true

  alias Cantella.MusicBrainz.Facts

  test "keeps every catalogue number, the first as the one number" do
    release = %{
      "id" => "r",
      "label-info" => [
        %{"label" => %{"name" => "Nettwerk"}, "catalog-number" => "PHCD-29"},
        %{"label" => %{"name" => "Nettwerk"}, "catalog-number" => "PHCD-29X"},
        %{"label" => %{"name" => "Nettwerk"}, "catalog-number" => "[none]"},
        %{"label" => %{"name" => "Nettwerk"}, "catalog-number" => "PHCD-29"}
      ]
    }

    facts = Facts.facts(release)
    assert facts["catalog_number"] == "PHCD-29"
    assert facts["catalog_numbers"] == ["PHCD-29", "PHCD-29X"]
  end

  test "a release with none has neither" do
    facts = Facts.facts(%{"id" => "r", "label-info" => [%{"catalog-number" => "[none]"}]})
    refute Map.has_key?(facts, "catalog_number")
    refute Map.has_key?(facts, "catalog_numbers")
  end
end
