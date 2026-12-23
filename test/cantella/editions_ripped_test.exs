defmodule Cantella.EditionsRippedTest do
  use ExUnit.Case, async: true

  alias Cantella.Editions

  @ours %{
    barcode: nil,
    catalog_number: nil,
    label: nil,
    country: nil,
    media: nil,
    year: nil,
    tracks: 14,
    local: []
  }

  defp found(formats),
    do: %{
      barcodes: [],
      catnos: [],
      labels: [],
      country: nil,
      year: nil,
      formats: formats,
      tracks: 14
    }

  test "a ripped disc can't be a download release" do
    ripped = Map.put(@ours, :ripped, true)

    assert "ripped" in Editions.compare(found(["Digital Media"]), ripped).disagrees
    assert "ripped" in Editions.compare(found(["File", "Digital Media"]), ripped).disagrees
  end

  test "a ripped disc may be any release that has a physical format, or none known" do
    ripped = Map.put(@ours, :ripped, true)

    refute "ripped" in Editions.compare(found(["CD"]), ripped).disagrees
    refute "ripped" in Editions.compare(found(["Digital Media", "CD"]), ripped).disagrees
    refute "ripped" in Editions.compare(found([]), ripped).disagrees
  end

  test "without a rip log, a download release is no worse" do
    refute "ripped" in Editions.compare(found(["Digital Media"]), Map.put(@ours, :ripped, false)).disagrees
    refute "ripped" in Editions.compare(found(["Digital Media"]), @ours).disagrees
  end

  test "a download counts against a ripped disc more than a differing catalogue number does" do
    ripped = Map.merge(@ours, %{ripped: true, catalog_number: "AAA 1"})

    cd = Editions.compare(%{found(["CD"]) | catnos: ["BBB 2"]}, ripped)
    download = Editions.compare(%{found(["Digital Media"]) | catnos: ["AAA 1"]}, ripped)

    # The download matches the catalogue number and is still the worse fit.
    assert "catalog_number" in cd.disagrees
    assert Editions.score(cd) > Editions.score(download)
  end
end
