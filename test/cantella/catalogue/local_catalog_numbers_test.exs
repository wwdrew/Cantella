defmodule Cantella.Catalogue.LocalCatalogNumbersTest do
  use ExUnit.Case, async: true

  alias Cantella.Catalogue.LocalCatalogNumbers, as: Local
  alias Cantella.Editions

  @folder "Carcass/Carcass - Surgical Steel (NB 3042-2)/01 1985"

  test "a catalogue number written in a path or comment is found, however it's spaced" do
    assert Local.mentions?([@folder], "NB 3042-2")
    assert Local.mentions?([@folder], "NB3042-2")
    assert Local.mentions?(["cat: nb-3042-2, ripped 2013"], "NB 3042-2")
  end

  test "part of a longer number, a short one or a bare year isn't a mention" do
    refute Local.mentions?([@folder], "NB 3042")
    refute Local.mentions?([@folder], "NB 3042-0")
    refute Local.mentions?(["Surgical Steel (2013)"], "2013")
    refute Local.mentions?(["CD 1"], "CD1")
    refute Local.mentions?([@folder], nil)
  end

  test "an edition whose number the files mention agrees, whatever the tag says" do
    ours = %{
      barcode: nil,
      catalog_number: "WRONG 001",
      label: nil,
      country: nil,
      media: nil,
      year: nil,
      tracks: nil,
      local: [@folder]
    }

    found = %{
      barcodes: [],
      catnos: ["NB 3042-2"],
      labels: [],
      country: nil,
      year: nil,
      formats: [],
      tracks: nil
    }

    assert "catalog_number" in Editions.compare(found, ours).agrees
    assert "catalog_number" in Editions.compare(%{found | catnos: ["NB 9999-9"]}, ours).disagrees
  end
end
