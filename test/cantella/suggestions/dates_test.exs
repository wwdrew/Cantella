defmodule Cantella.Suggestions.DatesTest do
  use ExUnit.Case, async: true

  alias Cantella.Suggestions.Reading

  test "a full date is never swapped for a vaguer one it starts with" do
    assert Reading.vaguer_date?(:date, "1990-08-28", "1990")
    assert Reading.vaguer_date?(:original_date, "1990-08-28", "1990-08")
    refute Reading.vaguer_date?(:date, "1990", "1990-08-28")
    refute Reading.vaguer_date?(:date, "1990-08-28", "1991")
    refute Reading.vaguer_date?(:date, "1990-08-28", "1990-08-28")
    refute Reading.vaguer_date?(:label, "Columbia", "Col")
  end

  test "sources giving one date to different precision are one option" do
    options = [
      %{value: "1990", sources: ["discogs"]},
      %{value: "1990-08-28", sources: ["musicbrainz"]}
    ]

    assert [%{value: "1990-08-28", sources: sources}] = Reading.join_dates(options, :date)
    assert Enum.sort(sources) == ["discogs", "musicbrainz"]
  end

  test "different dates stay as a conflict" do
    options = [
      %{value: "1990", sources: ["discogs"]},
      %{value: "1991-02-01", sources: ["musicbrainz"]}
    ]

    assert length(Reading.join_dates(options, :date)) == 2
    assert Reading.join_dates(options, :label) == options
  end
end
